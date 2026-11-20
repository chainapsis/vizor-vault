// Deterministic public presentation fixtures, not custody/camera acceptance.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/ui/connection_state_controller.dart';

import 'support/connection_state_fake.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/controller_messages.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/scan_progress_bar.dart';
import 'package:vault/ui/vault_semantic_ids.dart';
import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/unified_scan_controller.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/welcome_screen.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

class _CaptureApp extends AppController {
  _CaptureApp(
    super.signer, {
    required super.vaultService,
    required super.passphraseService,
    required super.networkService,
    required super.accountDisplayNameStore,
    required super.accountAvatarStore,
  });
  bool scanFailure = false;
  bool unavailable = false, actionBusy = false;
  @override
  bool get busy => actionBusy || super.busy;
  @override
  bool get homeAccessUnavailable => unavailable || super.homeAccessUnavailable;
  @override
  UnifiedScanFailureNotice? get unifiedScanFailureNotice => scanFailure
      ? const UnifiedScanFailureNotice(
          message: ControllerMessage(ControllerMessageCode.unifiedScanFailed),
          supportCode: 'native',
        )
      : null;
}

void main() {
  setUpAll(loadCaptureFonts);
  const capture = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
  for (final size in [
    const Size(393, 852),
    const Size(375, 812),
    const Size(360, 747),
    const Size(320, 740),
  ]) {
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 1.05, if (size.width == 320) 2.0]) {
        final viewport = (
          name:
              '${size.width.toInt()}-${size.height.toInt()}-${scale.toString().replaceAll('.', '_')}-${brightness.name}',
          size: size,
          textScale: scale,
          brightness: brightness,
        );
        for (final scene in [
          'welcome',
          'welcome-notice',
          'welcome-back',
          'home',
          'home-first-run',
          'home-first-run-attention',
          'home-exposure',
          'home-scan-failure',
          'home-passphrase',
          'home-unavailable',
          'home-busy',
          'home-connection-warning',
          'scan',
          'scan-progress',
          'scan-permission',
        ]) {
          testWidgets('draft screen capture $scene ${viewport.name}', (
            t,
          ) async {
            final previousShadows = debugDisableShadows;
            debugDisableShadows = false;
            try {
              configureCaptureViewport(
                t,
                viewport,
                safeArea: true,
                devicePixelRatio: 3,
              );
              if (size.width == 393) {
                t.view.padding = const FakeViewPadding(top: 165, bottom: 102);
                t.view.viewPadding = const FakeViewPadding(
                  top: 165,
                  bottom: 102,
                );
              }
              final signer = VaultController(CustodyObservationNative());
              final passphrase = PassphraseFake()
                ..selected = scene == 'home-passphrase'
                    ? WalletContextKind.passphrase
                    : WalletContextKind.base;
              final app = _CaptureApp(
                signer,
                vaultService: MemoryVaultService(
                  state: VaultState.locked,
                  profile: 'android-strongbox',
                ),
                passphraseService: passphrase,
                networkService: RemovalNetworkService(),
                accountDisplayNameStore: _Names(),
                accountAvatarStore: MemoryAvatarStore(),
              );
              addTearDown(() {
                app.dispose();
                signer.dispose();
              });
              await app.refreshInventory();
              app.scanFailure = scene == 'home-scan-failure';
              app.unavailable = scene == 'home-unavailable';
              app.actionBusy = scene == 'home-busy';
              final connection = ConnectionStateController(
                ConnectionFake()
                  ..result = const ConnectionObservation(
                    support: ConnectionSupport.observed,
                    airplaneMode: ConnectionSetting.off,
                    wifi: ConnectionSetting.on,
                    bluetooth: ConnectionSetting.off,
                    usbDebugging: UsbDebuggingSetting.unknown,
                  ),
              );
              addTearDown(connection.dispose);
              if (scene == 'home-connection-warning') {
                connection.onLifecycle(AppLifecycleState.resumed);
                await t.pump();
              }
              final messenger = TestDefaultBinaryMessengerBinding
                  .instance
                  .defaultBinaryMessenger;
              messenger.setMockMethodCallHandler(
                const MethodChannel('com.keplr.vizor.vault/native'),
                (call) async {
                  if (call.method == 'networkState') {
                    return {
                      'version': 1,
                      'network': 1,
                      'epoch': signerNetworkState.epoch + 1,
                    };
                  }
                  throw MissingPluginException();
                },
              );
              await verifyNativeSignerNetwork();
              addTearDown(
                () => messenger.setMockMethodCallHandler(
                  const MethodChannel('com.keplr.vizor.vault/native'),
                  null,
                ),
              );
              if (scene == 'home-first-run') {
                app.recoveryMessage = AppMessage.setupCompleted;
              }
              if (scene == 'home-exposure' ||
                  scene == 'home-first-run-attention') {
                app.recoveryMessage = AppMessage.phraseScreenshotExposure;
              }
              final key = GlobalKey();
              Widget home() => HomeScreen(
                controller: app,
                connectionState: scene == 'home-connection-warning'
                    ? connection
                    : null,
                firstRun: scene.startsWith('home-first-run'),
                onDismissIntroduction: () {},
              );
              final Widget screen;
              if (scene.startsWith('welcome')) {
                screen = WelcomeScreen(
                  onCreate: () {},
                  onRestore: () {},
                  onBack: scene == 'welcome-back' ? () {} : null,
                  notice: scene == 'welcome-notice'
                      ? AppCopy.message(AppMessage.recoveryInterrupted)
                      : null,
                );
              } else if (scene.startsWith('scan')) {
                screen = ScanCardBackdrop(
                  builder: (_) => home(),
                  child: SharedScanPresentation(
                    camera: const ColoredBox(color: Color(0xFF666666)),
                    message: scene == 'scan-permission'
                        ? ScreenCopy.allowCameraAccess
                        : scene == 'scan-progress'
                        ? 'Receiving request… 75% estimated'
                        : 'Show a signing request or receiving address from your wallet app.',
                    permissionRequired: scene == 'scan-permission',
                    bottomNavigationBar: scene == 'scan-permission'
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              VaultButton(
                                label: ScreenCopy.openSettings,
                                onPressed: () {},
                              ),
                              const SizedBox(height: 8),
                              VaultButton(
                                label: ScreenCopy.tryAgain,
                                onPressed: () {},
                              ),
                            ],
                          )
                        : null,
                    progress: scene == 'scan-progress' ? .75 : null,
                    onCancel: () async {},
                  ),
                );
              } else {
                screen = Scaffold(body: home());
              }
              await t.pumpWidget(
                RepaintBoundary(
                  key: key,
                  child: MaterialApp(
                    debugShowCheckedModeBanner: false,
                    theme: buildAppTheme(brightness),
                    home: screen,
                  ),
                ),
              );
              await t.pump();
              await t.pump(const Duration(milliseconds: 600));
              expect(t.takeException(), isNull);
              Map<String, Object?> rect(Finder finder) {
                if (finder.evaluate().isEmpty) return {};
                final r = t.getRect(finder.first);
                return {
                  'x': r.left,
                  'y': r.top,
                  'width': r.width,
                  'height': r.height,
                };
              }

              Future<void> captureFrame(String suffix) => captureDesignSurface(
                t,
                boundaryKey: key,
                scenario: '$scene$suffix',
                viewport: viewport,
                primaryControls: const [],
                devicePixelRatio: 3,
                evidence: {
                  'publicPresentationOnly': true,
                  'cameraPixels':
                      'uniform public fixture; not native camera evidence',
                  'geometryLogicalPoints': {
                    'darkCard': rect(
                      find.byKey(const ValueKey('home-vault-card')),
                    ),
                    'dial': rect(find.byType(HomeDialButton)),
                    'scanTarget': rect(
                      find.byKey(
                        const ValueKey(VaultSemanticIds.actionScanRequest),
                      ),
                    ),
                    'attentionSheet': rect(
                      find.byKey(const ValueKey('home-attention-sheet')),
                    ),
                    'connect': rect(
                      find.byKey(
                        const ValueKey(VaultSemanticIds.homeConnectWallet),
                      ),
                    ),
                    'checkAddress': rect(
                      find.byKey(
                        const ValueKey('vault.home.check_receive_address'),
                      ),
                    ),
                    'close': rect(
                      find.byKey(
                        const ValueKey(VaultSemanticIds.requestCancel),
                      ),
                    ),
                    'scanCard': rect(
                      find.byKey(const ValueKey('scan-modal-card')),
                    ),
                    'cameraWindow': rect(
                      find.byKey(const ValueKey('scan-viewport-square')),
                    ),
                    'progress': rect(find.byType(ScanProgressBar)),
                    'welcomeTitle': rect(
                      find.text(ScreenCopy.vaultInYourHands),
                    ),
                    'create': rect(
                      find.byKey(const ValueKey('welcome-create')),
                    ),
                    'restore': rect(
                      find.byKey(const ValueKey('welcome-restore')),
                    ),
                  },
                },
              );
              await captureFrame('');
              final target = scene.startsWith('welcome')
                  ? find.byKey(const ValueKey('welcome-restore'))
                  : scene == 'home-first-run'
                  ? find.text(ScreenCopy.firstScanGuidance)
                  : scene.startsWith('scan')
                  ? find.text(ScreenCopy.scanKeepCameraGuidance)
                  : find.text(signerNetworkState.signerNetworkLabel);
              final before = target.evaluate().isEmpty
                  ? null
                  : t.getTopLeft(target.first);
              if (before != null) {
                await t.ensureVisible(target.first);
                await t.pump();
                if ((t.getTopLeft(target.first) - before).distance > .1) {
                  await captureFrame('-lower');
                }
              }
            } finally {
              debugDisableShadows = previousShadows;
            }
          }, skip: capture.isEmpty);
        }
      }
    }
  }
}
