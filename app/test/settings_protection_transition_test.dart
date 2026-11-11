import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/uiux_round1_capture.dart';

enum _Outcome { success, cancel, failure }

const _viewports = <CaptureViewport>[
  (
    name: 'light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: 'dense-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final class _Names implements AccountDisplayNameStore {
  Future<AccountDisplayName?> Function()? read;
  @override
  Future<AccountDisplayName?> load() async => read == null
      ? AccountDisplayName.fromLocalInput('Travel')
      : await read!();
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

final class _Metadata implements SetupMetadataService {
  @override
  Future<VaultSetupMetadata?> load() async => null;
}

final class _Qr implements QrAutoCloseService {
  @override
  Future<QrAutoClosePreference> read() async => const QrAutoClosePreference(
    enabled: false,
    revision: 1,
    retryRequired: false,
  );
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async => QrAutoCloseResult(
    QrAutoClosePreference(
      enabled: enabled,
      revision: expectedRevision + 1,
      retryRequired: false,
    ),
    QrAutoCloseOutcome.committed,
  );
  @override
  Future<void> cancel(String id) async {}
}

void main() {
  WalletSelectionSession.observe('0100000000000000');
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  setUpAll(loadCaptureFonts);
  for (final profile in [
    RecoveryProfile.iosKeychain,
    RecoveryProfile.androidStrongBox,
  ]) {
    for (final viewport in _viewports) {
      for (final startsOnTestnet in [false, true]) {
        for (final outcome in _Outcome.values) {
          final scenario =
              '${profile.wireId}-${startsOnTestnet ? 'to-mainnet' : 'to-testnet'}-${outcome.name}';
          testWidgets('$scenario Protection at16ms ${viewport.name}', (
            tester,
          ) async {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            configureCaptureViewport(
              tester,
              viewport,
              safeArea: true,
              devicePixelRatio: 3,
            );
            var network = startsOnTestnet ? 2 : 1;
            var epoch = signerNetworkState.epoch + 1;
            final nativeReply = Completer<Object?>();
            final messenger = TestDefaultBinaryMessengerBinding
                .instance
                .defaultBinaryMessenger;
            messenger.setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'networkState') {
                return {'version': 1, 'network': network, 'epoch': epoch};
              }
              if (call.method == 'walletSelectionSession') {
                return {'version': 1, 'session': '0100000000000000'};
              }
              if (call.method == 'networkSwitch') return nativeReply.future;
              if (call.method == 'appVersion') {
                return {
                  'version': 1,
                  'name': 'host test',
                  'build': 'f2c',
                  'supportedNetworkUpgrade': 'public upgrade',
                };
              }
              throw MissingPluginException(call.method);
            });
            addTearDown(
              () => messenger.setMockMethodCallHandler(channel, null),
            );
            await verifyNativeSignerNetwork();
            final signer = VaultController(
              CustodyObservationNative()
                ..profile = profile.wireId
                ..platform = profile == RecoveryProfile.iosKeychain
                    ? 'ios'
                    : 'android',
            );
            final vault = MemoryVaultService(
              state: VaultState.locked,
              profile: profile.wireId,
            );
            final names = _Names();
            final app = AppController(
              signer,
              vaultService: vault,
              passphraseService: PassphraseFake(),
              accountDisplayNameStore: names,
              accountAvatarStore: MemoryAvatarStore(),
              setupMetadataService: _Metadata(),
              qrAutoCloseService: _Qr(),
              initialStage: AppStage.shell,
            );
            addTearDown(() {
              app.dispose();
              signer.dispose();
            });
            await app.refreshInventory();
            app.selectSection(AppSection.settings);
            final boundary = GlobalKey();
            await tester.pumpWidget(
              MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness).copyWith(
                  platform: profile == RecoveryProfile.iosKeychain
                      ? TargetPlatform.iOS
                      : TargetPlatform.android,
                ),
                home: RepaintBoundary(
                  key: boundary,
                  child: ListenableBuilder(
                    listenable: app,
                    builder: (context, _) => ProductShell(controller: app),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final scrollable = find.byType(Scrollable).last;
            await tester.scrollUntilVisible(
              find.text('Protected by'),
              120,
              scrollable: scrollable,
            );
            await tester.ensureVisible(find.text('Protected by'));
            await tester.pumpAndSettle();
            Finder row() => find
                .byType(VaultListRow)
                .evaluate()
                .where(
                  (e) => (e.widget as VaultListRow).label == 'Protected by',
                )
                .map((e) => find.byWidget(e.widget))
                .single;
            Finder group() => find
                .ancestor(of: row(), matching: find.byType(VaultSurface))
                .first;
            final idleGroup = tester.getRect(group());
            final idleRow = tester.getRect(row());
            const label = 'Passcode and device passcode';
            void sample() {
              final currentGroup = tester.getRect(group());
              final currentRow = tester.getRect(row());
              expect(tester.widget<VaultListRow>(row()).value, label);
              expect(currentGroup.size, idleGroup.size);
              expect(currentRow.size, idleRow.size);
              expect(
                currentRow.topLeft - currentGroup.topLeft,
                idleRow.topLeft - idleGroup.topLeft,
              );
              if (app.networkFailure == null && app.networkMessage == null) {
                expect(currentGroup, idleGroup);
              }
              final qr = find.byKey(const ValueKey('qr-auto-close-switch'));
              final switches = tester.widgetList<VaultToggle>(
                find.descendant(of: qr, matching: find.byType(VaultToggle)),
              );
              expect(switches, hasLength(1));
              expect(
                switches.single.onChanged != null,
                !app.busy && !app.qrAutoClose.busy && app.qrAutoClose.available,
              );
              expect(switches.single.value, isFalse);
              expect(tester.takeException(), isNull);
            }

            Future<void> pumpFrames() async {
              for (var frame = 0; frame < 4; frame++) {
                await tester.pump(const Duration(milliseconds: 16));
                sample();
              }
            }

            sample();

            final inventoryReply = Completer<VaultInventory>();
            final nameReply = Completer<AccountDisplayName?>();
            if (outcome == _Outcome.success) {
              vault.onInventory = () => inventoryReply.future;
            }
            names.read = () => nameReply.future;
            var completed = false;
            final operation = app
                .switchNetwork(!startsOnTestnet)
                .whenComplete(() => completed = true);
            await pumpFrames();

            if (outcome == _Outcome.success) {
              network = startsOnTestnet ? 1 : 2;
              nativeReply.complete({
                'version': 1,
                'network': network,
                'epoch': ++epoch,
              });
              await pumpFrames();
              expect(app.inventory, isNull);

              inventoryReply.complete(
                VaultInventory.fromNative({
                  'version': 1,
                  'state': 'locked',
                  'profile': profile.wireId,
                  'recoveryEligible': true,
                }),
              );
              await pumpFrames();
            } else {
              nativeReply.completeError(
                PlatformException(
                  code: switch (outcome) {
                    _Outcome.cancel => 'vault_cancelled',
                    _Outcome.failure => 'vault_expired',
                    _ => 'vault_expired',
                  },
                ),
              );

              await pumpFrames();
            }
            nameReply.complete(AccountDisplayName.fromLocalInput('Target'));
            for (var frame = 0; frame < 60 && !completed; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
              sample();
              await tester.runAsync(
                () async => Future<void>.delayed(Duration.zero),
              );
            }
            expect(completed, isTrue);
            await operation;
            await tester.pumpAndSettle();
            sample();
            if (outcome == _Outcome.failure) {
              expect(app.networkFailure, isNotNull);
            }

            await tester.pumpWidget(const SizedBox.shrink());
          });
        }
      }
    }
  }
}
