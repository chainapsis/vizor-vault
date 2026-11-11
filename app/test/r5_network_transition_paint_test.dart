import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/privacy_events.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/setup_metadata_service.dart';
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
import 'support/uiux_round1_capture.dart';

enum _Outcome {
  success,
  nameFirst,
  avatarFirst,
  metadataDelay,
  credential,
  background,
  detached,
  nameFailure,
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

final class _AvatarBundle extends CachingAssetBundle {
  _AvatarBundle(this.holdTarget);
  final bool holdTarget;
  Completer<ByteData>? requested;
  @override
  Future<ByteData> load(String key) {
    if (holdTarget && key == AccountAvatar.profile03.assetPath) {
      return (requested ??= Completer<ByteData>()).future;
    }
    return rootBundle.load(key);
  }

  Future<void> release() async {
    final bytes = await rootBundle.load(AccountAvatar.profile03.assetPath);
    requested!.complete(bytes);
  }
}

final class _Handoffs implements CredentialHandoffEvents {
  final events = StreamController<CredentialHandoffEvent>.broadcast(sync: true);
  @override
  Stream<CredentialHandoffEvent> get credentialHandoffs => events.stream;
  void send(bool begin, {bool launched = false}) {
    final event = CredentialHandoffEvent.parse({
      'version': 1,
      'phase': launched
          ? 'launched'
          : begin
          ? 'begin'
          : 'end',
      'purpose': 'entry',
      'id': null,
      'token': 'ab' * 32,
      if (begin) 'remainingMs': 120000 else 'reason': 'completed',
    })!;
    events.add(event);
    expect(event.accepted, isTrue);
  }
}

final class _Metadata implements SetupMetadataService {
  Future<VaultSetupMetadata?> Function() read = () async => null;
  @override
  Future<VaultSetupMetadata?> load() => read();
}

const _capture = bool.fromEnvironment('F2B_CAPTURE');
const _traceDirectory = String.fromEnvironment('F2B_TRACE_DIRECTORY');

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
  setUpAll(() async {
    if (_capture) await loadCaptureFonts();
  });

  for (final viewport in _viewports) {
    for (final startsOnTestnet in [false, true]) {
      for (final outcome in _Outcome.values) {
        final direction = startsOnTestnet
            ? 'Testnet to Mainnet'
            : 'Mainnet to Testnet';
        testWidgets(
          '$direction ${outcome.name} keeps paired Settings paint at 16ms (${viewport.name})',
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

            if (_capture) {
              configureCaptureViewport(
                tester,
                viewport,
                safeArea: true,
                devicePixelRatio: 3,
              );
            }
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
                  'build': 'r5-f2',
                  'supportedNetworkUpgrade': 'public upgrade',
                };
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
            final handoffs = _Handoffs();
            addTearDown(handoffs.events.close);
            final names = _Names();
            final metadata = _Metadata();
            final avatars = MemoryAvatarStore()
              ..stored = AccountAvatar.profile06;
            final app = AppController(
              signer,
              vaultService: vault,
              passphraseService: passphrase,
              accountDisplayNameStore: names,
              credentialHandoffEvents: handoffs,
              accountAvatarStore: avatars,
              setupMetadataService: metadata,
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

            final boundary = GlobalKey();
            final bundle = _AvatarBundle(
              outcome == _Outcome.background || outcome == _Outcome.detached,
            );
            await tester.pumpWidget(
              MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: DefaultAssetBundle(
                  bundle: bundle,
                  child: RepaintBoundary(
                    key: boundary,
                    child: ListenableBuilder(
                      listenable: app,
                      builder: (context, _) => ProductShell(controller: app),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            await precacheVisibleImages(tester);
            expect(_row(tester, 'Name').value, 'Travel');
            _expectNormalAvatar(tester, AccountAvatar.profile06);
            final idleGeometry = _accountGeometry(tester);
            (String?, String?, AccountAvatar?) pair() => (
              _row(tester, 'Name').value,
              _row(tester, 'Profile image').value,
              (_row(tester, 'Profile image').trailing! as AccountAvatarImage)
                  .avatar,
            );
            final initialPair = pair();
            final frames = [initialPair];
            Future<void> pumpFrame() async {
              await tester.pump(const Duration(milliseconds: 16));
              frames.add(pair());
              final images = tester.widgetList<RawImage>(
                find.descendant(
                  of: find.byWidget(_row(tester, 'Profile image')),
                  matching: find.byType(RawImage),
                ),
              );
              expect(images, hasLength(1));
              expect(
                images.single.image,
                isNotNull,
                reason: 'No blank image frame during replacement',
              );
              expect(find.text('—'), findsNothing);
              expect(find.text('None'), findsNothing);
              expect(
                find.text('Create or restore your wallet first.'),
                findsNothing,
              );
            }

            Future<void> capture(String state) async {
              if (!_capture) return;
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario:
                    '${startsOnTestnet ? 'to-mainnet' : 'to-testnet'}-${outcome.name}-$state',
                viewport: viewport,
                devicePixelRatio: 3,
                primaryControls: const ['Testnet'],
                evidence: {
                  'syntheticOnly': true,
                  'pair': [pair().$1, pair().$2, pair().$3?.name],
                },
              );
            }

            await capture('before');

            final inventoryReply = Completer<VaultInventory>();
            final contextReply = Completer<WalletContextKind>();
            final nameReply = Completer<AccountDisplayName?>();
            final avatarReply = Completer<AccountAvatar?>();
            final metadataReply = Completer<VaultSetupMetadata?>();
            if (const {
              _Outcome.success,
              _Outcome.nameFirst,
              _Outcome.avatarFirst,
              _Outcome.metadataDelay,
              _Outcome.credential,
              _Outcome.background,
              _Outcome.detached,
            }.contains(outcome)) {
              vault.onInventory = () => inventoryReply.future;
              passphrase.onContext = () => contextReply.future;
              names.onLoad = () => nameReply.future;
              avatars.onLoad = () => avatarReply.future;
              if (outcome == _Outcome.metadataDelay) {
                metadata.read = () => metadataReply.future;
              }
            } else if (outcome == _Outcome.cancel ||
                outcome == _Outcome.failure) {
              names.onLoad = () => nameReply.future;
              avatars.onLoad = () => avatarReply.future;
            } else if (outcome == _Outcome.prepaintCommit) {
              names.onLoad = () => nameReply.future;
              avatars.onLoad = () => avatarReply.future;
            } else if (outcome == _Outcome.nameFailure) {
              names.onLoad = () =>
                  Future.error(StateError('Synthetic name read failure'));
              metadata.read = () => metadataReply.future;
              avatars.stored = AccountAvatar.profile03;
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
              await pumpFrame();
              expect(
                app.networkBusy,
                outcome == _Outcome.prepaintCommit ? isFalse : isTrue,
              );
              _expectTransitionPaint(tester, app, idleGeometry);
            }

            if (outcome == _Outcome.credential) {
              handoffs.send(true);
              handoffs.send(true, launched: true);
              for (final state in [
                AppLifecycleState.inactive,
                AppLifecycleState.hidden,
                AppLifecycleState.paused,
              ]) {
                binding.handleAppLifecycleStateChanged(state);
                app.onLifecycle(state);
                binding.scheduleForcedFrame();
                await pumpFrame();
                _expectTransitionPaint(tester, app, idleGeometry);
              }
              handoffs.send(false);
              binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
              app.onLifecycle(AppLifecycleState.resumed);
              await pumpFrame();
              _expectTransitionPaint(tester, app, idleGeometry);
            }
            await capture('switch-pending');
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
              case _Outcome.nameFailure:
                network = startsOnTestnet ? 1 : 2;
                nativeReply.complete({
                  'version': 1,
                  'network': network,
                  'epoch': ++epoch,
                });
              case _Outcome.success:
              case _Outcome.nameFirst:
              case _Outcome.avatarFirst:
              case _Outcome.metadataDelay:
              case _Outcome.credential:
              case _Outcome.background:
              case _Outcome.detached:
                network = startsOnTestnet ? 1 : 2;
                nativeReply.complete({
                  'version': 1,
                  'network': network,
                  'epoch': ++epoch,
                });
                await pumpFrame();
                _expectTransitionPaint(tester, app, idleGeometry);
                inventoryReply.complete(
                  VaultInventory.fromNative({
                    'version': 1,
                    'state': 'locked',
                    'profile': RecoveryProfile.androidStrongBox.wireId,
                    'recoveryEligible': true,
                  }),
                );
                await pumpFrame();
                _expectTransitionPaint(tester, app, idleGeometry);
                contextReply.complete(WalletContextKind.base);
                await pumpFrame();
                _expectTransitionPaint(tester, app, idleGeometry);
                if (outcome == _Outcome.nameFirst) {
                  nameReply.complete(
                    AccountDisplayName.fromLocalInput('Target'),
                  );
                } else if (outcome == _Outcome.avatarFirst) {
                  avatarReply.complete(AccountAvatar.profile03);
                }
                for (var frame = 0; frame < 8; frame++) {
                  await pumpFrame();
                  _expectTransitionPaint(tester, app, idleGeometry);
                }
                await capture('one-read-pending');
                if (!nameReply.isCompleted) {
                  nameReply.complete(
                    AccountDisplayName.fromLocalInput('Target'),
                  );
                }
                if (!avatarReply.isCompleted) {
                  avatarReply.complete(AccountAvatar.profile03);
                }
              case _Outcome.prepaintCommit:
                nameReply.complete(AccountDisplayName.fromLocalInput('Target'));
                avatarReply.complete(AccountAvatar.profile03);
            }

            if (outcome == _Outcome.cancel || outcome == _Outcome.failure) {
              for (var i = 0; i < 8; i++) {
                await pumpFrame();
                _expectTransitionPaint(tester, app, idleGeometry);
              }
              nameReply.complete(AccountDisplayName.fromLocalInput('Travel'));
              avatarReply.complete(AccountAvatar.profile06);
            }

            if (outcome == _Outcome.metadataDelay ||
                outcome == _Outcome.nameFailure) {
              for (var i = 0; i < 8; i++) {
                await pumpFrame();
                expect(app.accountNames.busy, isFalse);
                expect(app.accountPresentationRefreshing, isTrue);
                _expectTransitionPaint(tester, app, idleGeometry);
              }
              await capture('metadata-pending');
              metadataReply.complete(null);
            }

            if (outcome == _Outcome.background ||
                outcome == _Outcome.detached) {
              for (var frame = 0; frame < 4; frame++) {
                await pumpFrame();
                _expectTransitionPaint(tester, app, idleGeometry);
              }
              expect(bundle.requested, isNotNull);
              await operation;
              app.onLifecycle(
                outcome == _Outcome.detached
                    ? AppLifecycleState.detached
                    : AppLifecycleState.paused,
              );
              expect(app.accountPresentationBackgrounded, isTrue);
              await tester.pump(const Duration(milliseconds: 16));
              expect(find.text('Travel'), findsNothing);
              expect(
                tester
                    .widgetList<AccountAvatarImage>(
                      find.byType(AccountAvatarImage),
                    )
                    .every((image) => image.avatar != AccountAvatar.profile06),
                isTrue,
              );
              await tester.runAsync(bundle.release);
              for (var frame = 0; frame < 4; frame++) {
                await tester.pump(const Duration(milliseconds: 16));
                expect(find.text('Travel'), findsNothing);
                expect(app.accountNameAvailable, isFalse);
                expect(tester.takeException(), isNull);
              }
              await tester.pumpWidget(const SizedBox.shrink());
              return;
            }

            for (var frame = 0; frame < 20 && !completed; frame++) {
              await pumpFrame();
              if (!completed) {
                _expectTransitionPaint(tester, app, idleGeometry);
              }
            }
            await operation;
            await tester.runAsync(
              () => precacheImage(
                ResizeImage.resizeIfNeeded(
                  (36 * tester.view.devicePixelRatio).ceil(),
                  (36 * tester.view.devicePixelRatio).ceil(),
                  AssetImage(
                    (app.accountAvatar ?? AccountAvatar.profile01).assetPath,
                  ),
                ),
                tester.element(find.byType(SettingsScreen)),
              ),
            );
            for (var frame = 0; frame < 4; frame++) {
              await pumpFrame();
            }
            expect(completed, isTrue);
            expect(app.networkBusy, isFalse);
            expect(
              find.text('Create or restore your wallet first.'),
              findsNothing,
            );
            expect(find.text('No wallet'), findsNothing);
            expect(tester.takeException(), isNull);

            if (const {
                  _Outcome.success,
                  _Outcome.nameFirst,
                  _Outcome.avatarFirst,
                  _Outcome.metadataDelay,
                  _Outcome.credential,
                }.contains(outcome) ||
                outcome == _Outcome.prepaintCommit) {
              expect(_row(tester, 'Name').value, 'Target');
              _expectNormalAvatar(tester, AccountAvatar.profile03);
            } else if (outcome == _Outcome.nameFailure) {
              expect(
                _row(tester, 'Name').value,
                'Couldn’t load. Tap to retry.',
              );
              _expectNormalAvatar(tester, AccountAvatar.profile03);
            } else if (outcome == _Outcome.presentationFailure) {
              expect(_row(tester, 'Name').value, 'Travel');
              expect(
                _row(tester, 'Profile image').value,
                'Image unavailable. Tap for options.',
              );
            } else {
              expect(_row(tester, 'Name').value, 'Travel');
              _expectNormalAvatar(tester, AccountAvatar.profile06);
            }
            if (outcome != _Outcome.presentationFailure &&
                outcome != _Outcome.nameFailure) {
              expect(_accountGeometry(tester), idleGeometry);
            }
            final finalPair = pair();
            var transitions = 0;
            var previous = initialPair;
            for (final observed in frames) {
              expect(observed, anyOf(initialPair, finalPair));
              if (observed != previous) transitions++;
              previous = observed;
            }
            expect(transitions, initialPair == finalPair ? 0 : 1);
            await capture('settled');
            if (_traceDirectory.isNotEmpty) {
              final dir = Directory(_traceDirectory)
                ..createSync(recursive: true);
              File(
                '${dir.path}/${startsOnTestnet ? 'to-mainnet' : 'to-testnet'}-${outcome.name}-${viewport.name}.json',
              ).writeAsStringSync(
                jsonEncode({
                  'intervalMs': 16,
                  'transitions': transitions,
                  'frames': [
                    for (final observed in frames)
                      [observed.$1, observed.$2, observed.$3?.name],
                  ],
                  'syntheticOnly': true,
                }),
              );
            }
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }
  }
}

VaultListRow _row(WidgetTester tester, String label) => tester
    .widgetList<VaultListRow>(find.byType(VaultListRow))
    .singleWhere((row) => row.label == label);

void _expectNormalAvatar(WidgetTester tester, AccountAvatar expected) {
  final row = _row(tester, 'Profile image');
  expect(row.value, isNull);
  expect((row.trailing! as AccountAvatarImage).avatar, expected);
}

void _expectTransitionPaint(
  WidgetTester tester,
  AppController app,
  _AccountGeometry idleGeometry,
) {
  final name = _row(tester, 'Name');
  final avatar = _row(tester, 'Profile image');
  expect(name.value, 'Travel');
  expect(name.onTap, isNull);
  expect(avatar.value, isNull);
  expect(avatar.onTap, isNull);
  expect(avatar.trailing, isA<AccountAvatarImage>());
  expect(
    (avatar.trailing! as AccountAvatarImage).avatar,
    AccountAvatar.profile06,
  );
  expect(find.text('Create or restore your wallet first.'), findsNothing);
  expect(find.text('No wallet'), findsNothing);
  expect(find.text('—'), findsNothing);
  expect(find.text('None'), findsNothing);
  expect(find.text('Loading…'), findsNothing);
  expect(find.text('Travel'), findsOneWidget);
  expect(find.text('Profile 06'), findsNothing);
  expect(find.text('Target'), findsNothing);
  expect(find.text('Profile 03'), findsNothing);
  final network = tester.widget<VaultListRow>(
    find.byKey(const ValueKey('network-row')),
  );
  expect(network.onTap, isNull);
  expect(_accountGeometry(tester), idleGeometry);
}

_AccountGeometry _accountGeometry(WidgetTester tester) {
  final name = _row(tester, 'Name');
  final profile = _row(tester, 'Profile image');
  return (
    name: tester.getRect(find.byWidget(name)),
    profile: tester.getRect(find.byWidget(profile)),
    nextAnchor: tester.getRect(find.byKey(const ValueKey('network-row'))),
    avatarSlot: tester.getRect(find.byWidget(profile.trailing!)),
  );
}
