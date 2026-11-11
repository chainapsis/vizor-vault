import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/privacy_events.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/uiux_round1_capture.dart';

class _Appearance implements AppAppearanceStore {
  @override
  Future<AppAppearance> read() async => AppAppearance.system;
  @override
  Future<void> write(AppAppearance value) async {}
}

class _Qr implements QrAutoCloseService {
  _Qr({this.credential = false});
  final bool credential;
  Completer<QrAutoCloseResult>? pending;
  @override
  Future<QrAutoClosePreference> read() async => QrAutoClosePreference(
    enabled: credential,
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
  }) {
    pending = Completer<QrAutoCloseResult>();
    return pending!.future;
  }
}

class _Handoffs implements CredentialHandoffEvents {
  final events = StreamController<CredentialHandoffEvent>.broadcast(sync: true);
  @override
  Stream<CredentialHandoffEvent> get credentialHandoffs => events.stream;
  bool send(String id, {required bool begin, bool launched = false}) {
    final event = CredentialHandoffEvent.parse({
      'version': 1,
      'phase': launched
          ? 'launched'
          : begin
          ? 'begin'
          : 'end',
      'purpose': 'qrPreference',
      'id': id,
      'token': 'ab' * 32,
      if (begin) 'remainingMs': 120000 else 'reason': 'completed',
    })!;
    events.add(event);
    return event.accepted;
  }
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
  WalletSelectionSession.observe('0100000000000000');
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
    for (final scenario in [
      'quiet-recheck',
      'foreground',
      'network',
      'credential',
    ]) {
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
          const channel = MethodChannel('com.chainapsis.seal/native');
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
          final qr = _Qr(credential: scenario == 'credential');
          final handoffs = _Handoffs();
          addTearDown(handoffs.events.close);
          final app = AppController(
            signer,
            vaultService: vault,
            networkService: PlatformNetworkService(),
            passphraseService: passphrase,
            accountDisplayNameStore: EditorStore(),
            accountAvatarStore: avatars,
            qrAutoCloseService: qr,
            credentialHandoffEvents: handoffs,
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
          final originalInspections = vault.inspections;
          final originalReads = avatars.loads;
          String? credentialId;
          final frames = <Map<String, Object?>>[];
          for (var f = 0; f < 26; f++) {
            if (f == 1) {
              if (scenario == 'credential') {
                operation = app.setQrAutoClose(false);
              } else if (scenario == 'network') {
                operation = app.switchNetwork(true);
              } else if (scenario == 'foreground') {
                app.onLifecycle(AppLifecycleState.paused);
                app.onLifecycle(AppLifecycleState.resumed);
              } else {
                operation = app.refreshInventory();
              }
            }
            if (scenario == 'credential') {
              if (f == 3) {
                credentialId = app.qrAutoClose.operationId!;
                expect(handoffs.send(credentialId, begin: true), isTrue);
                expect(
                  handoffs.send(credentialId, begin: true, launched: true),
                  isTrue,
                );
                app.onLifecycle(AppLifecycleState.inactive);
              }
              if (f == 4) app.onLifecycle(AppLifecycleState.hidden);
              if (f == 5) app.onLifecycle(AppLifecycleState.paused);
              if (f == 9) {
                expect(handoffs.send(credentialId!, begin: false), isTrue);
                qr.pending!.complete(
                  const QrAutoCloseResult(
                    QrAutoClosePreference(
                      enabled: false,
                      revision: 2,
                      retryRequired: false,
                    ),
                    QrAutoCloseOutcome.committed,
                  ),
                );
              }
              if (f == 13) app.onLifecycle(AppLifecycleState.resumed);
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
            final row = t
                .widgetList<VaultListRow>(find.byType(VaultListRow))
                .where((r) => r.label == 'Profile image')
                .firstOrNull;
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
              'rendered_label': row?.value,
              'accessible_image_label': row?.semanticsValue,
              'network': signerNetworkState.network,
            };
            frames.add(frame);
            all.add(frame);
            if (scenario == 'network') {
              // The live network transition retains the last acknowledged public
              // image until its successor presentation is complete.
              expect(imageModels, isNotEmpty);
              expect(imageModels.every((v) => v == avatar.id), isTrue);
              expect(row?.value, isNull);
              expect((row!.trailing! as AccountAvatarImage).avatar, avatar);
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
          if (scenario == 'credential') {
            expect(
              vault.inspections,
              originalInspections,
              reason: 'Credential resume must not add inventory checks',
            );
            expect(
              avatars.loads,
              originalReads,
              reason: 'Preserve ACK presentation without another native read',
            );
            expect(
              frames
                  .where((v) => (v['frame'] as int) >= 13)
                  .every(
                    (v) => (v['rendered_images'] as List).every(
                      (id) => id == avatar.id,
                    ),
                  ),
              isTrue,
              reason: 'A completed credential handoff must restore the existing ACK image instead of leaving the default',
            );
          }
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
