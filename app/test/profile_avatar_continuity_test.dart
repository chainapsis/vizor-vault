import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/core/design/appearance/app_appearance_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/settings/native/qr_auto_close_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/app/appearance/app_appearance_controller.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/visual_capture_helpers.dart';

class _Appearance implements AppAppearanceClient {
  @override
  Future<AppAppearance> read() async => AppAppearance.system;
  @override
  Future<void> write(AppAppearance value) async {}
}

class _Qr implements QrAutoCloseClient {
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
  }) async => throw UnimplementedError();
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
  WalletSelectionController.observe('0100000000000000');
  TestWidgetsFlutterBinding.ensureInitialized();
  const capture = bool.fromEnvironment('PROFILE_CONTINUITY_CAPTURE');
  const source = String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION');
  final all = <Map<String, Object?>>[];
  var captureDestinationReady = false;
  const view = (
    name: '375x812-light',
    size: Size(375, 812),
    textScale: 1.0,
    brightness: Brightness.light,
  );
  setUpAll(loadCaptureFonts);
  if (capture) {
    setUpAll(() async {
      _validateCaptureDestination(
        const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY'),
        source,
      );
      captureDestinationReady = true;
    });
  }
  tearDownAll(() {
    if (capture && captureDestinationReady) {
      final dir = Directory(
        const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY'),
      )..createSync(recursive: true);
      File('${dir.path}/frames.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'schema': 'vizor-vault.profile-continuity-frames.v1',
          'source': source,
          'cadence_ms': 16,
          'native_runtime': false,
          'capture_harness': 'new local test on the recorded product revision',
          'frames': all,
        }),
      );
    }
  });
  for (final avatar in [AccountAvatar.profile03, AccountAvatar.profile06]) {
    for (final scenario in ['quiet-recheck', 'foreground', 'network']) {
      testWidgets(
        '$scenario retains only verified ${avatar.id} presentation at 16ms',
        (t) async {
          configureCaptureViewport(
            t,
            view,
            safeArea: true,
            devicePixelRatio: 3,
          );
          t.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: false);
          const channel = MethodChannel('com.keplr.vizor.vault/native');
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          var network = 1, epoch = signerNetworkState.epoch + 1;
          Completer<Object?>? networkAck;
          messenger.setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'networkState') {
              return {'version': 1, 'network': network, 'epoch': epoch};
            }
            if (call.method == 'walletSelectionSession') {
              return {'version': 1, 'session': '0100000000000000'};
            }
            if (call.method == 'networkSwitch') {
              networkAck = Completer<Object?>();
              return networkAck!.future;
            }
            if (call.method == 'appVersion') {
              return {
                'version': 1,
                'name': 'host-only',
                'build': 'combined-profile',
                'supportedNetworkUpgrade': 'public upgrade',
              };
            }
            throw MissingPluginException(call.method);
          });
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          await verifyNativeSignerNetwork();
          final signer = VaultController(CustodyObservationNative());
          final avatars = MemoryAvatarStore()..stored = avatar;
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          );
          final passphrase = PassphraseFake();
          final qr = _Qr();
          final app = AppController(
            signer,
            vaultService: vault,
            networkService: PlatformSignerNetworkClient(),
            passphraseService: passphrase,
            accountDisplayNameStore: EditorStore(),
            accountAvatarStore: avatars,
            qrAutoCloseService: qr,
          );
          final appearance = AppAppearanceController(_Appearance());
          addTearDown(() {
            app.dispose();
            signer.dispose();
            appearance.dispose();
          });
          var initialized = false;
          unawaited(app.refreshInventory().then((_) => initialized = true));
          for (var f = 0; f < 100 && !initialized; f++) {
            await t.pump(const Duration(milliseconds: 16));
          }
          expect(initialized, isTrue);
          await appearance.load();
          app.selectSection(
            scenario == 'foreground' ? AppSection.home : AppSection.settings,
          );
          final boundary = GlobalKey();
          await t.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: AppAppearanceScope(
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
          );
          await t.pumpAndSettle();
          final avatarAck = Completer<AccountAvatar?>();
          avatars.onLoad = () => avatarAck.future;
          final inventoryAck = Completer<VaultInventory>();
          final contextAck = Completer<WalletContextKind>();
          if (scenario == 'network' || scenario == 'foreground') {
            vault.onInventory = () => inventoryAck.future;
            passphrase.onContext = () => contextAck.future;
          }
          Future<void>? operation;
          final frames = <Map<String, Object?>>[];
          for (var f = 0; f < 26; f++) {
            if (f == 1) {
              if (scenario == 'network') {
                operation = app.switchNetwork(true);
              } else if (scenario == 'foreground') {
                app.onLifecycle(AppLifecycleState.paused);
                app.onLifecycle(AppLifecycleState.resumed);
              } else {
                operation = app.refreshInventory();
              }
            }
            if (f == 5 && scenario == 'network') {
              expect(networkAck, isNotNull);
              network = 2;
              epoch++;
              networkAck!.complete({
                'version': 1,
                'network': network,
                'epoch': epoch,
              });
            }
            if (f == 9 && (scenario == 'network' || scenario == 'foreground')) {
              inventoryAck.complete(
                VaultInventory.fromNative({
                  'version': 1,
                  'state': 'locked',
                  'profile': RecoveryProfile.androidStrongBox.wireId,
                  'recoveryEligible': true,
                }),
              );
            }
            if (f == 13 &&
                (scenario == 'network' || scenario == 'foreground')) {
              contextAck.complete(WalletContextKind.base);
            }
            if (f == 21) avatarAck.complete(avatar);
            if (f > 0) await t.pump(const Duration(milliseconds: 16));
            final imageModels = t
                .widgetList<AccountAvatarImage>(find.byType(AccountAvatarImage))
                .map((v) => v.avatar?.id)
                .toList();
            final profile = vaultControl(VaultSemanticIds.settingsName);
            final profileLabel = profile.evaluate().isEmpty
                ? null
                : t.widget<Semantics>(profile).properties.label;
            final renderedPicture = t
                .widgetList<AccountAvatarImage>(
                  find.descendant(
                    of: profile,
                    matching: find.byType(AccountAvatarImage),
                  ),
                )
                .firstOrNull;
            final accessiblePicture =
                profileLabel?.contains(avatar.label) == true
                ? avatar.label
                : null;
            final frame = <String, Object?>{
              'scenario': scenario,
              'selection': avatar.id,
              'frame': f,
              'time_ms': f * 16,
              'has_viewing_context': app.hasViewingContext,
              'has_hidden_context': app.hasPassphraseWallet,
              'metadata_allowed': app.accountAvatars.allowed,
              'metadata_available': app.accountAvatars.available,
              'metadata_loading': app.accountAvatars.loading,
              'rendered_images': imageModels,
              'rendered_label': profileLabel,
              'accessible_image_label': accessiblePicture,
              'network': signerNetworkState.network,
            };
            frames.add(frame);
            all.add(frame);
            if (scenario == 'network') {
              // The live network transition retains the last acknowledged public
              // image until its successor presentation is complete.
              expect(imageModels, isNotEmpty);
              expect(imageModels.every((v) => v == avatar.id), isTrue);
              expect(accessiblePicture, avatar.label);
              expect(renderedPicture?.avatar, avatar);
            } else if (!app.accountAvatars.allowed ||
                !app.accountAvatars.available) {
              expect(
                imageModels.every((v) => v == null),
                isTrue,
                reason: 'Unknown/hidden/generation-unverified frames must stay masked',
              );
            }
            if (capture && captureDestinationReady) {
              final stem =
                  '$scenario-${avatar.id}-f${f.toString().padLeft(3, '0')}';
              await captureDesignSurface(
                t,
                boundaryKey: boundary,
                scenario: stem,
                viewport: view,
                primaryControls: const [],
                devicePixelRatio: 3,
                evidence: {
                  'source': source,
                  'controlled_frame': frame,
                  'nativeRuntime': false,
                },
              );
              frame['file'] = '$stem-${view.name}.png';
            }
          }
          await operation;
          expect(app.accountAvatar, avatar);
          expect(avatars.saves, 0);
          expect(t.takeException(), isNull);
          if (scenario == 'quiet-recheck') {
            final known = frames.where((v) => v['metadata_available'] == true);
            expect(
              known.map((v) => v['accessible_image_label']).toSet(),
              {avatar.label},
              reason: 'A verified cached image must keep its accessible label during a quiet read',
            );
            expect(
              known.every(
                (v) =>
                    (v['rendered_images'] as List).every((x) => x == avatar.id),
              ),
              isTrue,
            );
          }
          await t.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
