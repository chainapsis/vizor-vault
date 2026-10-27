import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

enum _Outcome {
  success,
  cancel,
  failure,
  cached,
  presentationFailure,
  prepaintCommit,
}

typedef _Viewport = ({
  String name,
  Size size,
  double textScale,
  Brightness brightness,
});

typedef _AccountGeometry = ({
  Rect name,
  Rect profile,
  Rect nextAnchor,
  Rect avatarSlot,
});

const _viewports = <_Viewport>[
  (
    name: 'light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: 'dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: 'dense-light',
    size: Size(320, 568),
    textScale: 2,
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
  AccountDisplayName stored = AccountDisplayName.fromLocalInput('Travel');
  Future<AccountDisplayName?> Function()? onLoad;

  @override
  Future<AccountDisplayName?> load() =>
      onLoad == null ? Future.value(stored) : onLoad!();

  @override
  Future<void> save(AccountDisplayName name) async => stored = name;

  @override
  Future<void> clear() async => stored = AccountDisplayName.defaultAccount0;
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
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');

  for (final viewport in _viewports) {
    for (final startsOnTestnet in [false, true]) {
      for (final outcome in _Outcome.values) {
        final direction = startsOnTestnet
            ? 'Testnet to Mainnet'
            : 'Mainnet to Testnet';
        testWidgets(
          '$direction ${outcome.name} keeps network-neutral Settings paint at 16ms (${viewport.name})',
          (tester) async {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            tester.view
              ..physicalSize = viewport.size
              ..devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue =
                viewport.textScale;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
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
              if (call.method == 'networkSwitch') return nativeReply.future;
              if (call.method == 'appVersion') {
                return {'version': 1, 'name': 'host test', 'build': 'r5-f2'};
              }
              throw MissingPluginException(call.method);
            });
            addTearDown(
              () => messenger.setMockMethodCallHandler(channel, null),
            );
            await verifyNativeSignerNetwork();

            final signer = VaultController(CustodyObservationNative());
            final vault = MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            );
            final passphrase = PassphraseFake();
            final names = _Names();
            final avatars = MemoryAvatarStore()
              ..stored = AccountAvatar.profile06;
            final app = AppController(
              signer,
              vaultService: vault,
              passphraseService: passphrase,
              accountDisplayNameStore: names,
              accountAvatarStore: avatars,
              qrAutoCloseService: _Qr(),
              initialStage: AppStage.shell,
            );
            addTearDown(() {
              app.dispose();
              signer.dispose();
            });
            await app.refreshInventory();
            await app.refreshAccountName();
            await app.refreshAccountAvatar();
            app.selectSection(AppSection.settings);

            await tester.pumpWidget(
              MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: ListenableBuilder(
                  listenable: app,
                  builder: (context, _) => ProductShell(controller: app),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(_row(tester, 'Name').value, 'Travel');
            expect(_row(tester, 'Profile image').value, 'Profile 06');
            final idleGeometry = _accountGeometry(tester);

            final inventoryReply = Completer<VaultInventory>();
            final contextReply = Completer<WalletContextKind>();
            final nameReply = Completer<AccountDisplayName?>();
            final avatarReply = Completer<AccountAvatar?>();
            if (outcome == _Outcome.success) {
              vault.onInventory = () => inventoryReply.future;
              passphrase.onContext = () => contextReply.future;
              names.onLoad = () => nameReply.future;
              avatars.onLoad = () => avatarReply.future;
            } else if (outcome == _Outcome.prepaintCommit) {
              names.onLoad = () => nameReply.future;
              avatars.onLoad = () => avatarReply.future;
            } else if (outcome == _Outcome.presentationFailure) {
              avatars.onLoad = () =>
                  Future.error(StateError('Synthetic avatar read failure'));
            }

            var completed = false;
            final operation = app
                .switchNetwork(!startsOnTestnet)
                .whenComplete(() => completed = true);
            if (outcome == _Outcome.prepaintCommit) {
              network = startsOnTestnet ? 1 : 2;
              nativeReply.complete({
                'version': 1,
                'network': network,
                'epoch': ++epoch,
              });
            }
            for (var frame = 0; frame < 4; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
              expect(
                app.networkBusy,
                outcome == _Outcome.prepaintCommit ? isFalse : isTrue,
              );
              _expectTransitionPaint(tester, app, idleGeometry);
            }

            switch (outcome) {
              case _Outcome.cancel:
                nativeReply.completeError(
                  PlatformException(code: 'vault_cancelled'),
                );
              case _Outcome.failure:
                nativeReply.completeError(
                  PlatformException(code: 'vault_expired'),
                );
              case _Outcome.cached:
              case _Outcome.presentationFailure:
                network = startsOnTestnet ? 1 : 2;
                nativeReply.complete({
                  'version': 1,
                  'network': network,
                  'epoch': ++epoch,
                });
              case _Outcome.success:
                network = startsOnTestnet ? 1 : 2;
                nativeReply.complete({
                  'version': 1,
                  'network': network,
                  'epoch': ++epoch,
                });
                await tester.pump(const Duration(milliseconds: 16));
                _expectTransitionPaint(tester, app, idleGeometry);
                inventoryReply.complete(
                  VaultInventory.fromNative({
                    'version': 1,
                    'state': 'locked',
                    'profile': RecoveryProfile.androidStrongBox.wireId,
                    'recoveryEligible': true,
                  }),
                );
                await tester.pump(const Duration(milliseconds: 16));
                _expectTransitionPaint(tester, app, idleGeometry);
                contextReply.complete(WalletContextKind.base);
                await tester.pump(const Duration(milliseconds: 16));
                _expectTransitionPaint(tester, app, idleGeometry);
                nameReply.complete(AccountDisplayName.fromLocalInput('Target'));
                avatarReply.complete(AccountAvatar.profile03);
              case _Outcome.prepaintCommit:
                nameReply.complete(AccountDisplayName.fromLocalInput('Target'));
                avatarReply.complete(AccountAvatar.profile03);
            }

            for (var frame = 0; frame < 20 && !completed; frame++) {
              await tester.pump(const Duration(milliseconds: 16));
              if (!completed) {
                _expectTransitionPaint(tester, app, idleGeometry);
              }
            }
            await operation;
            await tester.pump(const Duration(milliseconds: 16));
            expect(completed, isTrue);
            expect(app.networkBusy, isFalse);
            expect(
              find.text('Create or restore your wallet first.'),
              findsNothing,
            );
            expect(find.text('No wallet'), findsNothing);
            expect(tester.takeException(), isNull);

            if (outcome == _Outcome.success ||
                outcome == _Outcome.prepaintCommit) {
              expect(_row(tester, 'Name').value, 'Target');
              expect(_row(tester, 'Profile image').value, 'Profile 03');
            } else if (outcome == _Outcome.presentationFailure) {
              expect(_row(tester, 'Name').value, 'Travel');
              expect(
                _row(tester, 'Profile image').value,
                'Image unavailable. Tap for options.',
              );
            } else {
              expect(_row(tester, 'Name').value, 'Travel');
              expect(_row(tester, 'Profile image').value, 'Profile 06');
            }
            if (outcome != _Outcome.presentationFailure) {
              expect(_accountGeometry(tester), idleGeometry);
            }
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }
  }
}

HazeSettingsRow _row(WidgetTester tester, String label) => tester
    .widgetList<HazeSettingsRow>(find.byType(HazeSettingsRow))
    .singleWhere((row) => row.label == label);

void _expectTransitionPaint(
  WidgetTester tester,
  AppController app,
  _AccountGeometry idleGeometry,
) {
  final name = _row(tester, 'Name');
  final avatar = _row(tester, 'Profile image');
  expect(name.value, '—');
  expect(name.onTap, isNull);
  expect(avatar.value, '—');
  expect(avatar.onTap, isNull);
  expect(avatar.trailing, isA<SizedBox>());
  final reserved = avatar.trailing! as SizedBox;
  expect(reserved.width, 36);
  expect(reserved.height, 36);
  expect(
    find.descendant(
      of: find.byWidget(avatar),
      matching: find.byType(AccountAvatarImage),
    ),
    findsNothing,
  );
  expect(find.text('Create or restore your wallet first.'), findsNothing);
  expect(find.text('No wallet'), findsNothing);
  expect(find.text('Travel'), findsNothing);
  expect(find.text('Profile 06'), findsNothing);
  expect(find.text('Target'), findsNothing);
  expect(find.text('Profile 03'), findsNothing);
  expect(find.text('Profile 01'), findsNothing);
  final toggle = tester.widget<SwitchListTile>(
    find.byKey(const ValueKey('testnet-switch')),
  );
  expect(toggle.onChanged, isNull);
  expect(_accountGeometry(tester), idleGeometry);
}

_AccountGeometry _accountGeometry(WidgetTester tester) {
  final name = _row(tester, 'Name');
  final profile = _row(tester, 'Profile image');
  return (
    name: tester.getRect(find.byWidget(name)),
    profile: tester.getRect(find.byWidget(profile)),
    nextAnchor: tester.getRect(find.byKey(const ValueKey('testnet-switch'))),
    avatarSlot: tester.getRect(find.byWidget(profile.trailing!)),
  );
}
