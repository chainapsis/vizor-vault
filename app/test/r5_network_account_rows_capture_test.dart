import 'package:vault/data/wallet_selection_session.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/uiux_round1_capture.dart';

const _enabled = bool.fromEnvironment('R5_NETWORK_ACCOUNT_CAPTURE');
const _source = String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION');
const _directory = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
const _filter = String.fromEnvironment('R5_NETWORK_ACCOUNT_CAPTURE_FILTER');

const _views = <CaptureViewport>[
  (
    name: '375x812-light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375x812-dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320x568-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320x568-200-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

final _frames = <Map<String, Object?>>[];

final class _Names implements AccountDisplayNameStore {
  AccountDisplayName value = AccountDisplayName.fromLocalInput('Travel');
  Future<AccountDisplayName?> Function()? onLoad;

  @override
  Future<AccountDisplayName?> load() =>
      onLoad == null ? Future.value(value) : onLoad!();

  @override
  Future<void> save(AccountDisplayName name) async => value = name;

  @override
  Future<void> clear() async => value = AccountDisplayName.defaultAccount0;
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
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  if (!_enabled) {
    testWidgets('R5 network Account rows capture', (_) async {}, skip: true);
    return;
  }

  setUpAll(() async {
    expect(RegExp(r'^[0-9a-f]{40}$').hasMatch(_source), isTrue);
    expect(_directory.startsWith('/'), isTrue);
    await loadCaptureFonts();
  });

  final outcomes = _filter.isEmpty ? ['success', 'failure'] : [_filter];
  for (final viewport in _views) {
    for (final outcome in outcomes) {
      testWidgets('captures Account rows $outcome ${viewport.name} at 16ms', (
        tester,
      ) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);

        var network = 1;
        var epoch = signerNetworkState.epoch + 1;
        final nativeReply = Completer<Object?>();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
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
              'name': 'host capture',
              'build': 'r5-f2',
              'supportedNetworkUpgrade': 'public upgrade',
            };
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await verifyNativeSignerNetwork();

        final signer = VaultController(CustodyObservationNative());
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        );
        final passphrase = PassphraseFake();
        final names = _Names();
        final avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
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

        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: ListenableBuilder(
                listenable: app,
                builder: (context, _) => ProductShell(controller: app),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(scroll.position.pixels, 0);
        final baseline = _geometry(tester);
        expect(baseline.name.bottom, lessThanOrEqualTo(viewport.size.height));
        expect(
          baseline.profile.bottom,
          lessThanOrEqualTo(viewport.size.height),
        );

        final inventoryReply = Completer<VaultInventory>();
        final contextReply = Completer<WalletContextKind>();
        final nameReply = Completer<AccountDisplayName?>();
        final avatarReply = Completer<AccountAvatar?>();
        if (outcome == 'success') {
          vault.onInventory = () => inventoryReply.future;
          passphrase.onContext = () => contextReply.future;
          names.onLoad = () => nameReply.future;
          avatars.onLoad = () => avatarReply.future;
        } else if (outcome == 'prepaint') {
          names.onLoad = () => nameReply.future;
          avatars.onLoad = () => avatarReply.future;
        }

        var completed = false;
        Future<void>? operation;
        final lastFrame = outcome == 'prepaint' ? 4 : 10;
        for (var frame = 0; frame <= lastFrame; frame++) {
          if (frame == 1) {
            operation = app
                .switchNetwork(true)
                .whenComplete(() => completed = true);
            if (outcome == 'prepaint') {
              network = 2;
              nativeReply.complete({
                'version': 1,
                'network': network,
                'epoch': ++epoch,
              });
            }
          }
          if (frame == 4 && outcome != 'prepaint') {
            if (outcome == 'failure') {
              nativeReply.completeError(
                PlatformException(code: 'vault_expired'),
              );
            } else {
              network = 2;
              nativeReply.complete({
                'version': 1,
                'network': network,
                'epoch': ++epoch,
              });
            }
          }
          if (outcome == 'success' && frame == 6) {
            inventoryReply.complete(
              VaultInventory.fromNative({
                'version': 1,
                'state': 'locked',
                'profile': RecoveryProfile.androidStrongBox.wireId,
                'recoveryEligible': true,
              }),
            );
          }
          if (outcome == 'success' && frame == 7) {
            contextReply.complete(WalletContextKind.base);
          }
          if (outcome == 'success' && frame == 8) {
            names.value = AccountDisplayName.fromLocalInput('Target');
            avatars.stored = AccountAvatar.profile03;
            nameReply.complete(names.value);
            avatarReply.complete(avatars.stored);
          }
          if (outcome == 'prepaint' && frame == 3) {
            names.value = AccountDisplayName.fromLocalInput('Target');
            avatars.stored = AccountAvatar.profile03;
            nameReply.complete(names.value);
            avatarReply.complete(avatars.stored);
          }
          if (frame > 0) await tester.pump(const Duration(milliseconds: 16));
          await precacheVisibleImages(tester);

          final geometry = _geometry(tester);
          expect(geometry, baseline);
          expect(scroll.position.pixels, 0);
          expect(geometry.avatarSlot.width, 36);
          expect(geometry.avatarSlot.height, 36);
          expect(
            find.text('Create or restore your wallet first.'),
            findsNothing,
          );
          final nameRow = _row(tester, 'Name');
          final profileRow = _row(tester, 'Profile image');
          final phase = frame == 0
              ? 'before'
              : !completed
              ? 'pending'
              : 'settled';
          final stem =
              'r5-f2-account-$outcome-f${frame.toString().padLeft(3, '0')}';
          final evidence = <String, Object?>{
            'productSource': _source,
            'frame': frame,
            'timeMs': frame * 16,
            'phase': phase,
            'outcome': outcome,
            'network': signerNetworkState.name,
            'networkBusy': app.networkBusy,
            'operationCompleted': completed,
            'scrollOffset': scroll.position.pixels,
            'nameValue': nameRow.value,
            'profileValue': profileRow.value,
            'accountGeometry': _jsonGeometry(geometry),
            'baselineGeometry': _jsonGeometry(baseline),
            'geometryStable': geometry == baseline,
            'input': 'deterministic controller call; no user gesture',
            'nativeRuntime': false,
            'authenticationExecuted': false,
          };
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: stem,
            viewport: viewport,
            primaryControls: const ['Name', 'Profile image'],
            devicePixelRatio: 3,
            evidence: evidence,
          );
          _frames.add({
            'scenario': outcome,
            'viewport': viewport.name,
            'file': '$stem-${viewport.name}.png',
            ...evidence,
          });
        }
        await operation;
        expect(completed, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  tearDownAll(() {
    final output = Directory(_directory)..createSync(recursive: true);
    File('${output.path}/account-frames.json').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({'schema': 'vizor-vault.r5-f2-account-frames.v1', 'productionRevision': _source, 'syntheticOnly': true, 'cadenceMs': 16, 'fixedScrollOffset': 0, 'frames': _frames})}\n',
    );
  });
}

typedef _Geometry = ({
  Rect name,
  Rect profile,
  Rect nextAnchor,
  Rect avatarSlot,
});

VaultListRow _row(WidgetTester tester, String label) => tester
    .widgetList<VaultListRow>(find.byType(VaultListRow))
    .singleWhere((row) => row.label == label);

_Geometry _geometry(WidgetTester tester) {
  final name = _row(tester, 'Name');
  final profile = _row(tester, 'Profile image');
  return (
    name: tester.getRect(find.byWidget(name)),
    profile: tester.getRect(find.byWidget(profile)),
    nextAnchor: tester.getRect(find.byKey(const ValueKey('network-row'))),
    avatarSlot: tester.getRect(find.byWidget(profile.trailing!)),
  );
}

Map<String, Object> _jsonRect(Rect rect) => {
  'left': rect.left,
  'top': rect.top,
  'width': rect.width,
  'height': rect.height,
};

Map<String, Object> _jsonGeometry(_Geometry geometry) => {
  'name': _jsonRect(geometry.name),
  'profile': _jsonRect(geometry.profile),
  'nextAnchor': _jsonRect(geometry.nextAnchor),
  'avatarSlot': _jsonRect(geometry.avatarSlot),
};
