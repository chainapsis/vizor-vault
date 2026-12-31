import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart'
    show BackChevron;
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/core/qr/widgets/qr_presentation_surface.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/widgets/badge_note.dart';
import 'package:vizor_vault/core/design/widgets/warn_mark.dart';
import 'package:vizor_vault/core/design/widgets/dashed_outline.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart'
    show DetailRow;
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/account_display_native_fake.dart';
import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

/// The account's rows after the vault's name, in order.
void _expectRows(List<(String, String)> rows) {
  final shown = find.descendant(
    of: find.byKey(const ValueKey('account-share-metadata')),
    matching: find.byType(DetailRow),
  );
  expect([
    for (final element in shown.evaluate().skip(1))
      if (element.widget case final DetailRow row) (row.label, row.value),
  ], rows);
}

/// No vault shows a date beside its account QR.
void _expectNoDate() {
  expect(find.text('Created'), findsNothing);
  expect(
    find.textContaining(
      RegExp('wallet start|start date|first created', caseSensitive: false),
    ),
    findsNothing,
  );
}

const _connectWarning =
    "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.";

class _Presentation implements QrPresentationClient {
  final begins = <String>[];
  final acquired = <String>[];
  final ends = <String>[];
  final brightness = <bool>[];
  Future<void> Function(String)? onBegin;
  Future<void> Function(String)? onEnd;

  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    begins.add(id);
    brightness.add(boostBrightness);
    await onBegin?.call(id);
    acquired.add(id);
  }

  @override
  Future<void> end(String id) async {
    ends.add(id);
    await onEnd?.call(id);
  }
}

class _Rig {
  _Rig() {
    account.onReveal = () async => AccountDisplay.fromNative(fixture());
    app = AppController(
      signer,
      passphraseService: passphrase..sessions = vault.sessions,
      vaultService: vault,
      accountService: account,
    );
  }

  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: RecoveryProfile.androidStrongBox.wireId,
  );
  final account = RecordingAccountService();
  final passphrase = PassphraseFake();
  final presentation = _Presentation();
  late final walletSelections = vault.sessions;
  Duration now = Duration.zero;
  late final AppController app;

  Future<void> open() async {
    await app.refreshInventory();
    app.openAccountReveal();
  }

  Future<void> reveal() async {
    app.acknowledgeAccount(true);
    await app.revealAccount();
  }

  Future<void> dispose() async {
    await app.closeAccountReveal();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await walletSelections.close();
  }
}

Widget _host(_Rig rig, {GlobalKey? boundaryKey}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: buildAppTheme(Brightness.light),
  darkTheme: buildAppTheme(Brightness.dark),
  themeMode: ThemeMode.system,
  home: RepaintBoundary(
    key: boundaryKey,
    child: ListenableBuilder(
      listenable: rig.app,
      builder: (_, _) => rig.app.stage == AppStage.accountReveal
          ? AccountScreen(
              controller: rig.app,
              presentationService: rig.presentation,
            )
          : ProductShell(controller: rig.app),
    ),
  ),
);

Future<void> _pump(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

Future<void> _observeNetwork(int network) async {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  messenger.setMockMethodCallHandler(
    channel,
    (_) async => {
      'version': 1,
      'network': network,
      'epoch': signerNetworkState.epoch + 1,
    },
  );
  try {
    await verifyNativeSignerNetwork();
  } finally {
    installDefaultAccountDisplayNativeFake();
  }
}

VaultInventory _lockedInventory() => VaultInventory.fromNative({
  'version': 1,
  'state': VaultState.locked.name,
  'profile': RecoveryProfile.androidStrongBox.wireId,
  'recoveryEligible': true,
});

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'account QR stays at its scroll boundary during an iOS pull $brightness',
      (tester) async {
        final viewport = (
          name: 'iOS-375-100-${brightness.name}',
          size: const Size(375, 812),
          textScale: 1.0,
          brightness: brightness,
        );
        configureCaptureViewport(tester, viewport, safeArea: true);
        final rig = _Rig();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await rig.dispose();
        });
        await rig.open();
        await rig.reveal();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness, platform: TargetPlatform.iOS),
            home: RepaintBoundary(
              key: boundary,
              child: ListenableBuilder(
                listenable: rig.app,
                builder: (_, _) => AccountScreen(
                  controller: rig.app,
                  presentationService: rig.presentation,
                ),
              ),
            ),
          ),
        );
        await _pump(tester);
        final scrollable = find
            .descendant(
              of: find.byType(AccountScreen),
              matching: find.byType(Scrollable),
            )
            .first;
        final position = tester.state<ScrollableState>(scrollable).position;
        final before = tester.getRect(
          find.byKey(const ValueKey('account-share-metadata')),
        );
        final gesture = await tester.startGesture(const Offset(180, 350));
        await gesture.moveBy(const Offset(0, 120));
        await tester.pump(const Duration(milliseconds: 16));
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'account-qr-pull-boundary',
          viewport: viewport,
          primaryControls: const [ScreenCopy.done],
          evidence: const {
            'publicAccountVector': true,
            'gesture': 'downward pull held',
          },
        );
        expect(position.pixels, position.minScrollExtent);
        expect(
          tester.getRect(find.byKey(const ValueKey('account-share-metadata'))),
          before,
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(rig.presentation.begins, hasLength(1));
        expect(rig.presentation.ends, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'help changes density once without reacquiring the lease or moving content',
    (tester) async {
      final rig = _Rig();
      await rig.open();
      await rig.reveal();
      await tester.pumpWidget(_host(rig));
      await _pump(tester);
      final display = rig.app.accountDisplay!;
      final plate = find.byKey(const ValueKey('qr-plate-square'));
      final slot = find.byKey(const ValueKey('account-qr-controls-slot'));
      final metadata = find.byKey(const ValueKey('account-share-metadata'));
      final initialPlate = tester.getRect(plate);
      final initialSlot = tester.getRect(slot);
      final initialMetadata = tester.getRect(metadata);
      expect(find.text('Part 1 of 2'), findsNothing);
      expect(find.bySemanticsLabel(ScreenCopy.pauseQr), findsNothing);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrAccountFrame(1)),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.qrAccountFrame(2)),
        findsOneWidget,
      );
      await tester.tap(find.text(ScreenCopy.scanNotWorking));
      await _pump(tester);
      expect(
        tester.widget<QrFramePlayer>(find.byType(QrFramePlayer)).frames,
        same(display.coarserFrames.first),
      );
      expect(find.text(ScreenCopy.scanNotWorking), findsNothing);
      expect(
        tester
            .widget<QrFramePlayer>(find.byType(QrFramePlayer))
            .onCoarserDensity,
        isNull,
      );
      expect(tester.getRect(plate), initialPlate);
      expect(tester.getRect(slot), initialSlot);
      expect(tester.getRect(metadata), initialMetadata);
      expect(find.text('Part 1 of 4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('qr-frame-previous')));
      await _pump(tester);
      expect(find.text('Part 4 of 4'), findsOneWidget);
      expect(find.bySemanticsLabel(ScreenCopy.playQr), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 750));
      expect(find.text('Part 4 of 4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('qr-frame-next')));
      await _pump(tester);
      expect(find.text('Part 1 of 4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('qr-frame-play-pause')));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Part 2 of 4'), findsOneWidget);
      expect(rig.presentation.begins, hasLength(1));
      expect(rig.presentation.ends, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
      expect(
        display.coarserFrames
            .expand((frames) => frames)
            .every((frame) => frame.isClosed),
        isTrue,
      );
    },
  );

  for (final size in [const Size(375, 812), const Size(412, 915)]) {
    testWidgets('account help keeps plate and guidance fixed at $size', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = size
        ..padding = const FakeViewPadding(top: 47, bottom: 34)
        ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.reset);
      final rig = _Rig();
      addTearDown(rig.dispose);

      await rig.open();
      await rig.reveal();
      await tester.pumpWidget(_host(rig));
      await _pump(tester);
      final plate = find.byKey(const ValueKey('qr-plate-square'));
      final metadata = find.byKey(const ValueKey('account-share-metadata'));
      final slot = find.byKey(const ValueKey('account-qr-controls-slot'));
      final plateRect = tester.getRect(plate),
          metadataRect = tester.getRect(metadata),
          slotRect = tester.getRect(slot);
      expect(slotRect.top - plateRect.bottom, 8);

      expect(plateRect.width, inInclusiveRange(272, 327));
      expect(
        tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position
            .maxScrollExtent,
        0,
      );

      expect(find.byType(ResponseQrPresentation), findsNothing);
      expect(find.text('Part 1 of 2'), findsNothing);
      await tester.tap(find.text(ScreenCopy.scanNotWorking));
      await _pump(tester);
      for (final action in [
        'qr-frame-previous',
        'qr-frame-play-pause',
        'qr-frame-next',
      ]) {
        expect(
          tester.getSize(find.byKey(ValueKey(action))).shortestSide,
          greaterThanOrEqualTo(48),
        );
      }
      expect(tester.getRect(plate), plateRect);
      expect(tester.getRect(metadata), metadataRect);
      expect(tester.getRect(slot), slotRect);
      for (final key in ['previous', 'play-pause', 'next']) {
        final control = tester.getRect(find.byKey(ValueKey('qr-frame-$key')));
        expect(control.top - plateRect.bottom, 8);
        expect(metadataRect.top - control.bottom, 8);
      }
      expect(find.text('Part 1 of 4'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('qr-frame-next')));
      await _pump(tester);
      expect(find.text('Part 2 of 4'), findsOneWidget);
      expect(find.bySemanticsLabel(ScreenCopy.playQr), findsOneWidget);
      expect(tester.getRect(metadata), metadataRect);
      final warning = find.text(ScreenCopy.accountQrAccessCaution);
      await tester.ensureVisible(warning);
      await _pump(tester);
      expect(warning.hitTestable(), findsOneWidget);
      expect(rig.presentation.begins, hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final imported in [false, true]) {
    for (final viewport in [
      (size: const Size(375, 812), scale: 1.0),
      (size: const Size(412, 915), scale: 1.0),
      (size: const Size(375, 812), scale: 2.0),
      (size: const Size(320, 740), scale: 2.0),
    ]) {
      testWidgets(
        'account details and fixed help slot imported=$imported $viewport',
        (tester) async {
          final previousNetwork = signerNetworkState.network;
          await _observeNetwork(1);
          addTearDown(() => _observeNetwork(previousNetwork));
          configureCaptureViewport(tester, (
            name: 'account-layout',
            size: viewport.size,
            textScale: viewport.scale,
            brightness: Brightness.light,
          ), safeArea: true);
          final rig = _Rig();
          addTearDown(rig.dispose);
          await rig.open();
          await rig.reveal();
          await tester.pumpWidget(_host(rig));
          await _pump(tester);
          _expectRows([(ScreenCopy.networkLabel, ScreenCopy.zcashMainnet)]);
          _expectNoDate();
          final plate = find.byKey(const ValueKey('qr-plate-square'));
          final slot = find.byKey(const ValueKey('account-qr-controls-slot'));
          final help = find.text(ScreenCopy.scanNotWorking);
          if (viewport.scale == 1) {
            expect(tester.getSize(plate).width, 327);
            expect(
              tester
                  .state<ScrollableState>(find.byType(Scrollable))
                  .position
                  .maxScrollExtent,
              0,
            );
          } else {
            expect(tester.getSize(plate).width, 272);
          }
          if (help.hitTestable().evaluate().isEmpty) {
            await tester.ensureVisible(help);
          }
          await _pump(tester);
          final beforeSlot = tester.getRect(slot),
              beforePlate = tester.getRect(plate);
          final label = tester.getRect(help);
          expect(tester.widget<Text>(help).textAlign, TextAlign.center);
          expect(label.top, greaterThanOrEqualTo(beforeSlot.top));
          expect(label.bottom, lessThanOrEqualTo(beforeSlot.bottom));
          await tester.tap(help);
          await _pump(tester);
          expect(tester.getRect(slot), beforeSlot);
          expect(tester.getRect(plate), beforePlate);
          expect(find.bySemanticsLabel('Previous frame'), findsOneWidget);
          final pause = tester.getRect(
            find.byKey(const ValueKey('qr-frame-play-pause')),
          );
          final part = find.textContaining('Part ');
          if (part.evaluate().isNotEmpty) {
            expect(pause.center.dx, lessThan(viewport.size.width / 2));
            final partRect = tester.getRect(part);
            final nextRect = tester.getRect(
              find.byKey(const ValueKey('qr-frame-next')),
            );
            expect(partRect.left, greaterThanOrEqualTo(nextRect.right + 12));
            expect(partRect.right, lessThan(beforeSlot.right));
          } else {
            final expand = find.byKey(const ValueKey('qr-expand'));
            final center = expand.evaluate().isEmpty
                ? pause.center.dx
                : (tester
                              .getCenter(
                                find.byKey(const ValueKey('qr-frame-previous')),
                              )
                              .dx +
                          tester.getCenter(expand).dx) /
                      2;
            expect(center, closeTo(viewport.size.width / 2, 0.01));
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _Rig rig;

  setUpAll(loadCaptureFonts);

  setUp(() async {
    WalletSelectionController.observe('0100000000000000');
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    rig = _Rig();
    await rig.open();
  });

  tearDown(() async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await rig.dispose();
  });

  for (final viewport in <CaptureViewport>[
    (
      name: 'small',
      size: const Size(320, 568),
      textScale: 1.0,
      brightness: Brightness.light,
    ),
    (
      name: 'large',
      size: const Size(430, 932),
      textScale: 2.0,
      brightness: Brightness.dark,
    ),
  ]) {
    testWidgets(
      'full-screen account QR keeps its lease and clock on ${viewport.name}',
      (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 2,
        );
        final boundary = GlobalKey();
        await rig.reveal();
        await tester.pumpWidget(
          RepaintBoundary(key: boundary, child: _host(rig)),
        );
        await _pump(tester);
        final player = tester.state(find.byType(QrFramePlayer));
        final plate = find.byKey(const ValueKey('qr-plate-square'));
        final original = tester.getRect(plate);
        final first = vaultControl(VaultSemanticIds.qrAccountFrame(1));
        final qrNode = tester.getSemantics(first);
        if (Theme.of(tester.element(first)).platform ==
            TargetPlatform.android) {
          expect(qrNode.hint, isEmpty);
          expect(qrNode.hintOverrides?.onTapHint, ScreenCopy.enlargeQr);
        } else {
          expect(qrNode.hint, ScreenCopy.enlargeQr);
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'inline-account',
          viewport: viewport,
          primaryControls: const [ScreenCopy.enlargeQr],
          devicePixelRatio: 2,
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(plate);
        await _pump(tester);
        final close = vaultControl(VaultSemanticIds.qrCloseFullscreen);
        expect(close.hitTestable(), findsOneWidget);
        expect(tester.getSize(first), Size.square(viewport.size.width - 24));
        expect(tester.getCenter(first), viewport.size.center(Offset.zero));
        expect(find.text(ScreenCopy.accountQr).hitTestable(), findsNothing);
        expect(find.text(ScreenCopy.done).hitTestable(), findsNothing);
        expect(
          vaultSemanticsControl(VaultSemanticIds.accountExportHide),
          findsNothing,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'fullscreen-account',
          viewport: viewport,
          primaryControls: const [ScreenCopy.closeFullscreenQr],
          devicePixelRatio: 2,
        );
        await tester.pump(const Duration(milliseconds: 150));
        final second = vaultControl(VaultSemanticIds.qrAccountFrame(2));
        expect(second, findsOneWidget);
        await tester.tap(second);
        await _pump(tester);
        expect(tester.getRect(plate), original);
        await tester.tap(plate);
        await _pump(tester);
        await tester.tap(close);
        await _pump(tester);
        expect(close, findsNothing);
        expect(tester.state(find.byType(QrFramePlayer)), same(player));
        expect(rig.presentation.begins, hasLength(1));
        expect(rig.presentation.ends, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('Connect keeps the chosen QR option when the active pane moves', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(864, 800);
    addTearDown(tester.view.reset);
    final postQuantum = vaultControl(VaultSemanticIds.accountExportPostQuantum);
    final show = vaultControl(VaultSemanticIds.accountExportApprove);
    void expectToggled(bool value) => expect(
      tester
          .getSemantics(postQuantum)
          .getSemanticsData()
          .flagsCollection
          .isToggled,
      value ? ui.Tristate.isTrue : ui.Tristate.isFalse,
    );

    for (final (x, left, right) in [
      (420.0, 0.0, 420.0),
      (360.0, 384.0, 864.0),
    ]) {
      tester.view.displayFeatures = [
        ui.DisplayFeature(
          bounds: Rect.fromLTWH(x, 0, 24, 800),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
      if (left == 0) await tester.pumpWidget(_host(rig));
      await tester.pumpAndSettle();
      for (final target in [
        find.byType(BackChevron),
        find.text('Connect Vizor Wallet'),
        find.text('Scan the QR.'),
        find.text(_connectWarning),
        postQuantum,
        show,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(left));
        expect(rect.right, lessThanOrEqualTo(right));
      }
      expect(tester.getRect(show).width, right - left - 48);
      expect(show.hitTestable(), findsOneWidget);
      if (left == 0) {
        // Off by default on either network.
        expectToggled(false);
        await setAccountQrPostQuantumKeys(tester, true);
      }
      expectToggled(true);
      expect(rig.account.reveals, isEmpty);
    }
    await setAccountQrPostQuantumKeys(tester, false);
    await tester.tap(show);
    await _pump(tester);
    expect(rig.account.reveals, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('account QR and playback stay together across a hinge resize', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await rig.reveal();
    await tester.pumpWidget(_host(rig));
    await _pump(tester);
    final player = tester.state(find.byType(QrFramePlayer));
    final plate = find.byKey(const ValueKey('qr-plate-square'));
    final done = vaultControl(VaultSemanticIds.accountExportHide);
    expect(tester.getSize(plate), const Size.square(327));

    const hinge = Rect.fromLTWH(420, 0, 24, 800);
    tester.view
      ..physicalSize = const Size(864, 800)
      ..displayFeatures = [
        ui.DisplayFeature(
          bounds: hinge,
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
    await _pump(tester);
    expect(tester.state(find.byType(QrFramePlayer)), same(player));
    final square = tester.getRect(plate);
    expect(square.size, const Size.square(327));
    final matrix = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is QrMatrixPainter,
    );
    expect(tester.getRect(matrix), square.deflate(16));
    final painter =
        tester.widget<CustomPaint>(matrix).painter! as QrMatrixPainter;
    expect(painter.quietZoneOutside, 16);
    final help = find.text(ScreenCopy.scanNotWorking);
    for (final target in [
      find.text(ScreenCopy.vaultQrCode),
      plate,
      help,
      find.byKey(const ValueKey('account-share-metadata')),
      find.text(ScreenCopy.accountQrAccessCaution),
      done,
    ]) {
      final rect = tester.getRect(target);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(hinge.left));
    }
    await tester.tap(help);
    await _pump(tester);
    expect(tester.getRect(plate), square);
    final pause = vaultControl(VaultSemanticIds.qrPause);
    expect(pause.hitTestable(), findsOneWidget);
    expect(tester.getRect(pause).right, lessThanOrEqualTo(hinge.left));

    tester.view.resetDisplayFeatures();
    tester.view.physicalSize = const Size(320, 740);
    await _pump(tester);
    expect(tester.getSize(plate), const Size.square(VaultQrPlate.responseSide));
    expect(pause.hitTestable(), findsOneWidget);
    expect(done.hitTestable(), findsOneWidget);
    expect(rig.presentation.begins, hasLength(1));
    expect(rig.presentation.ends, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (size, scale) in [
    (const Size(393, 852), 1.0),
    (const Size(375, 812), 1.05),
    (const Size(320, 740), 2.0),
  ]) {
    testWidgets(
      'Connect warning precedes reveal and failure stays next to button $size/$scale',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(_host(rig));
        await tester.pumpAndSettle();
        final button = vaultControl(VaultSemanticIds.accountExportPostQuantum);
        if (scale <= 1.05) {
          final warning = tester.getRect(find.text(_connectWarning));
          expect(warning.top, greaterThanOrEqualTo(47 + 74));
          final primary = vaultControl(VaultSemanticIds.accountExportApprove);
          expect(
            warning.bottom,
            lessThanOrEqualTo(tester.getRect(primary).top),
          );
          expect(
            tester.getRect(button).bottom,
            lessThanOrEqualTo(tester.getRect(primary).top),
          );
        }
        rig.account.onReveal = () =>
            Future.error(const NativeFailure('vault_unavailable'));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        expect(button.hitTestable(), findsOneWidget);
        await setAccountQrPostQuantumKeys(tester, false);
        expect(rig.account.reveals, isEmpty);
        await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
        await tester.pumpAndSettle();
        expect(rig.account.reveals, hasLength(1));
        expect(rig.app.accountMessage, isNotNull);
        final failure = find.text(AppCopy.message(rig.app.accountMessage!));
        final note = tester.widget<BadgeNote>(
          find.ancestor(of: failure, matching: find.byType(BadgeNote)),
        );
        expect(note.icon, VaultIcons.warnLine);
        expect(note.mark, isNull);
        expect(note.balanceText, isFalse);
        final disclosure = tester.widget<BadgeNote>(
          find.ancestor(
            of: find.text(_connectWarning),
            matching: find.byType(BadgeNote),
          ),
        );
        expect(disclosure.balanceText, isFalse);
        await tester.ensureVisible(failure);
        await tester.pumpAndSettle();
        expect(failure.hitTestable(), findsOneWidget);
        expect(
          tester.getRect(failure).bottom,
          lessThanOrEqualTo(tester.getRect(button).top),
        );
        expect(tester.getRect(failure).top, greaterThanOrEqualTo(47 + 74));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Connect offers one labelled switch for the optional keys', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(_host(rig));
      await tester.pumpAndSettle();
      final node = tester.getSemantics(
        find.bySemanticsIdentifier(VaultSemanticIds.accountExportPostQuantum),
      );
      final data = node.getSemanticsData();
      expect(data.identifier, VaultSemanticIds.accountExportPostQuantum);
      expect(data.label, 'Post-quantum transparent');
      expect(
        data.hint,
        'Public on chain. Add only if you need a post-quantum transparent address.',
      );
      // Off by default on either network.
      expect(data.flagsCollection.isToggled, ui.Tristate.isFalse);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(rig.account.reveals, isEmpty);
      tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.tap,
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<Semantics>(vaultControl(data.identifier))
            .properties
            .toggled,
        isTrue,
      );
      await setAccountQrPostQuantumKeys(tester, false);
      expect(rig.account.reveals, isEmpty);
      await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
      await _pump(tester);
      expect(rig.account.reveals, hasLength(1));
      expect(rig.presentation.begins, rig.account.reveals);
      await rig.app.closeAccountReveal();
      await tester.pumpAndSettle();
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'Connect instructions do not duplicate the QR action identifier',
    (tester) async {
      await tester.pumpWidget(_host(rig));
      await tester.pumpAndSettle();
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.accountExportApprove),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.accountExportPostQuantum),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.reviewDetails),
        findsNothing,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.accountExportHowToConnect),
        findsNothing,
      );
      for (final label in [
        'Go to Import account › Connect Vizor Vault.',
        'Choose what to include in the QR. Tap Show QR, then confirm.',
        'Scan the QR.',
      ]) {
        final step = find.text(label);
        await tester.ensureVisible(step);
        expect(step, findsOneWidget);
      }
      expect(rig.account.reveals, isEmpty);
    },
  );

  testWidgets('Connect names each phone before the real reveal action', (
    tester,
  ) async {
    await tester.pumpWidget(_host(rig));
    await tester.pumpAndSettle();
    expect(find.text('Vizor Wallet · 2nd phone'), findsNWidgets(2));
    expect(find.text('Vizor Vault · This phone'), findsOneWidget);
    expect(find.byType(WalletAppIcon), findsNWidgets(2));
    expect(find.byType(VaultAppIcon), findsOneWidget);
    expect(
      find.text('Go to Import account › Connect Vizor Vault.'),
      findsOneWidget,
    );
    expect(find.text('Scan the QR.'), findsOneWidget);
    for (final number in [1, 2, 3]) {
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Step $number of 3.',
        ),
        findsOneWidget,
      );
    }
    final step = find.text(
      'Choose what to include in the QR. Tap Show QR, then confirm.',
    );
    await tester.ensureVisible(step);
    expect(step.hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('Post-quantum transparent'));
    expect(find.text('Post-quantum transparent').hitTestable(), findsOneWidget);
    expect(rig.account.reveals, isEmpty);
  });

  for (final viewport in <CaptureViewport>[
    captureViewports.firstWhere(
      (v) => v.textScale == 1 && v.brightness == Brightness.light,
    ),
    (
      name: '375-light',
      size: Size(375, 812),
      textScale: 1,
      brightness: Brightness.light,
    ),
  ]) {
    for (final name in const ['created on this phone', 'restored']) {
      testWidgets(
        'Connect preserves viewing details and QR metadata for a vault $name at ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          if (viewport.size.width == 375) {
            tester.view.padding = const FakeViewPadding(top: 50, bottom: 34);
            tester.view.viewPadding = const FakeViewPadding(
              top: 50,
              bottom: 34,
            );
          }
          await tester.pumpWidget(_host(rig));
          await tester.pumpAndSettle();
          final keys = find.text('Post-quantum transparent');
          expect(keys.hitTestable(), findsOneWidget);
          expect(find.text(_connectWarning), findsOneWidget);
          expect(
            find.text('Go to Import account › Connect Vizor Vault.'),
            findsOneWidget,
          );
          expect(
            find.text(
              'Choose what to include in the QR. Tap Show QR, then confirm.',
            ),
            findsOneWidget,
          );
          expect(find.text('Scan the QR.'), findsOneWidget);
          final authenticatedReads = rig.vault.authenticatedInspections;
          expect(rig.account.reveals, isEmpty);
          expect(rig.presentation.begins, isEmpty);
          await setAccountQrPostQuantumKeys(tester, false);
          expect(rig.account.reveals, isEmpty);
          await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
          await _pump(tester);
          expect(rig.vault.authenticatedInspections, authenticatedReads);
          _expectNoDate();
          expect(find.text('Details'), findsNothing);
          final player = tester.widget<QrFramePlayer>(
            find.byType(QrFramePlayer).last,
          );
          expect(player.maxSide, 327);
          if (kSignerNetwork == 'testnet') {
            final card = find.byKey(const ValueKey('account-share-metadata'));
            final network = tester.widget<DetailRow>(
              find.descendant(
                of: card,
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is DetailRow &&
                      widget.label == ScreenCopy.networkLabel,
                ),
              ),
            );
            expect(network.valueColor, tester.element(card).colors.warnInk);
          }
          expect(player.platePadding, 16);
          expect(player.quietZoneInPlate, isTrue);
          final plate = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          final matrix = tester.getRect(
            find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is QrMatrixPainter,
            ),
          );
          expect(plate.width, inInclusiveRange(272, 327));
          expect(plate.height, plate.width);
          expect(matrix.width, closeTo(plate.width - 32, .001));
          expect(matrix.height, matrix.width);
          expect(matrix.left - plate.left, 16);
          final heading = tester.getRect(find.text(ScreenCopy.vaultQrCode));

          // Every account export uses the same navigation heading.
          expect(plate.top - heading.bottom, closeTo(23, .1));
          final viewportRect = tester.getRect(find.byType(Scrollable).first);
          expect(viewportRect.contains(plate.topLeft), isTrue);
          expect(viewportRect.contains(plate.bottomRight), isTrue);
          expect(find.text('Part 1 of 2'), findsNothing);
          expect(find.text(ScreenCopy.accountQrAccessCaution), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.runAsync(rig.app.closeAccountReveal);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  // The rows make room for themselves, not at the QR's expense.
  for (final (kind, side) in [
    ('created', 327.0),
    ('restored', 327.0),
    ('hidden', 327.0),
  ]) {
    for (final (nativeNetwork, label) in [
      (1, ScreenCopy.zcashMainnet),
      (2, ScreenCopy.zcashTestnet),
    ]) {
      testWidgets('a 375x812 QR keeps its size: $kind $label', (tester) async {
        final previousNetwork = signerNetworkState.network;
        await _observeNetwork(nativeNetwork);
        addTearDown(() => _observeNetwork(previousNetwork));
        configureCaptureViewport(tester, (
          name: 'account-size',
          size: const Size(375, 812),
          textScale: 1.0,
          brightness: Brightness.light,
        ), safeArea: true);
        final rig = _Rig();
        addTearDown(rig.dispose);

        if (kind == 'hidden') {
          rig.passphrase.selected = WalletContextKind.passphrase;
        }
        await rig.open();
        await rig.reveal();
        await tester.pumpWidget(_host(rig));
        await _pump(tester);
        _expectRows([(ScreenCopy.networkLabel, label)]);
        _expectNoDate();
        final plate = find.byKey(const ValueKey('qr-plate-square'));
        expect(tester.getSize(plate).width, side);
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable))
              .position
              .maxScrollExtent,
          0,
        );
        await tester.runAsync(rig.app.closeAccountReveal);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets(
    'account QR uses its exact revealed id only after the display lease is acquired',
    (tester) async {
      rig.app.connectionIntroductionPending = true;
      final reveal = Completer<AccountDisplay>();
      final begin = Completer<void>();
      addTearDown(() {
        if (!begin.isCompleted) begin.complete();
      });
      rig.account.onReveal = () => reveal.future;
      rig.presentation.onBegin = (_) => begin.future;
      await tester.pumpWidget(_host(rig));
      await tester.pumpAndSettle();
      expect(find.text(_connectWarning), findsOneWidget);
      expect(rig.app.accountDisplayId, isNull);
      expect(rig.presentation.begins, isEmpty);
      await setAccountQrPostQuantumKeys(tester, false);
      expect(rig.account.reveals, isEmpty);
      await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
      await _pump(tester);
      expect(rig.app.accountDisplayId, isNull);
      expect(rig.account.reveals, hasLength(1));
      expect(rig.presentation.begins, isEmpty);

      reveal.complete(AccountDisplay.fromNative(fixture()));
      await _pump(tester);
      final id = rig.account.reveals.single;
      expect(rig.app.accountDisplayId, id);
      expect(rig.presentation.begins, [id]);
      expect(rig.presentation.brightness, [false]);
      expect(rig.app.connectionIntroductionPending, isTrue);
      expect(find.text('Preparing QR…'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint && widget.painter is QrMatrixPainter,
        ),
        findsNothing,
      );
      final preparingRect = tester.getRect(find.byType(VaultQrPlate));

      begin.complete();
      await _pump(tester);
      expect(rig.app.connectionIntroductionPending, isFalse);
      expect(find.byType(QrFramePlayer), findsOneWidget);
      expect(tester.getRect(find.byType(VaultQrPlate)), preparingRect);
      await tester.scrollUntilVisible(
        find.text(ScreenCopy.accountQrAccessCaution),
        150,
      );
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.accountQrAccessCaution), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.accountExportHide).hitTestable(),
        findsOneWidget,
      );
      final display = rig.app.accountDisplay!;
      await tester.tap(vaultControl(VaultSemanticIds.accountExportHide));
      expect(rig.app.accountDisplayId, isNull);
      expect(display.isClosed, isTrue);
      await _pump(tester);
      expect(rig.presentation.ends, [id]);
      expect(rig.account.cancellations, [id]);
      expect(find.byType(QrFramePlayer), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
    },
  );

  testWidgets(
    'presentation failure clears only after a later display is acknowledged',
    (tester) async {
      rig.app.connectionIntroductionPending = true;
      rig.presentation.onBegin = (_) async =>
          throw const NativeFailure('qr_presentation_unconfirmed');
      await tester.pumpWidget(_host(rig));

      await rig.reveal();
      await tester.pumpAndSettle();

      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.accountDisplay, isNull);
      expect(rig.app.connectionIntroductionPending, isTrue);
      expect(
        find.text(
          'The account QR could not be displayed. Try showing it again.',
        ),
        findsOneWidget,
      );

      rig.presentation.onBegin = null;
      rig.app.openAccountReveal();
      await rig.reveal();
      await tester.pumpAndSettle();

      expect(rig.app.stage, AppStage.accountReveal);
      expect(rig.app.accountDisplay, isNotNull);
      expect(rig.app.recoveryMessage, isNull);
      expect(rig.app.connectionIntroductionPending, isFalse);
      await tester.runAsync(rig.app.closeAccountReveal);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('display acknowledgement preserves unrelated Home notices', (
    tester,
  ) async {
    rig.app.recoveryMessage = AppMessage.remainingRequestsCancelled;
    await tester.pumpWidget(_host(rig));

    await rig.reveal();
    await tester.pumpAndSettle();

    expect(rig.app.accountDisplay, isNotNull);
    expect(rig.app.recoveryMessage, AppMessage.remainingRequestsCancelled);
    await tester.runAsync(rig.app.closeAccountReveal);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'close before the first presented frame preserves connection guidance',
    (tester) async {
      final begin = Completer<void>();
      rig.app.connectionIntroductionPending = true;
      rig.presentation.onBegin = (_) => begin.future;
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      await _pump(tester);

      await tester.runAsync(() async {
        begin.complete();
        await Future<void>.delayed(Duration.zero);
      });
      final closing = rig.app.closeAccountReveal();
      await _pump(tester);
      await closing;

      expect(rig.app.connectionIntroductionPending, isTrue);
      expect(rig.app.stage, AppStage.shell);
      expect(find.byType(QrFramePlayer), findsNothing);
    },
  );

  testWidgets(
    'actual background before the first frame clears the old wallet guidance',
    (tester) async {
      final begin = Completer<void>();
      rig.app.connectionIntroductionPending = true;
      rig.presentation.onBegin = (_) => begin.future;
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      await _pump(tester);

      await tester.runAsync(() async {
        begin.complete();
        await Future<void>.delayed(Duration.zero);
      });
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      rig.walletSelections.retire(1);
      await _pump(tester);

      expect(rig.app.connectionIntroductionPending, isFalse);
      expect(rig.app.stage, AppStage.loading);
      expect(rig.app.homeAccountLabel, isNull);
      expect(find.byType(QrFramePlayer), findsNothing);
    },
  );

  for (final viewport in remainingScreenViewports.where(
    (item) => !item.name.startsWith('375'),
  )) {
    testWidgets('multipart Sapling account QR ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger = binding.defaultBinaryMessenger;
      final session = WalletSelectionController.latest!;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'walletSelectionSession':
            return {'version': 1, 'session': session};
          case 'selectedWalletSummary':
            expectSync(call.arguments, {'version': 2, 'session': session});
            return {'version': 2, 'number': 1, 'count': 1};
          default:
            return accountDisplayNativeReply(call) ??
                (throw MissingPluginException(call.method));
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await rig.dispose();
      rig = _Rig();
      await rig.open();
      final boundary = GlobalKey();
      await tester.pumpWidget(_host(rig, boundaryKey: boundary));
      await rig.reveal();
      await _pump(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('account-share-metadata')),
          matching: find.text(defaultAccountDisplayName),
        ),
        findsOneWidget,
      );
      final caution = find.text(ScreenCopy.accountQrAccessCaution);
      expect(caution, findsOneWidget);
      expect(rig.app.accountDisplay!.frames.length, 2);
      expect(find.text('Part 1 of 2'), findsNothing);
      expect(find.byType(ResponseQrPresentation), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'sapling-account-qr',
        viewport: viewport,
        primaryControls: const [ScreenCopy.done],
        evidence: const {
          'publicSaplingAccountVector': true,
          'densityFrames': [2, 4, 8],
        },
      );
      if (viewport.textScale > 1) {
        await tester.ensureVisible(caution);
        await tester.pump();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'sapling-account-warning',
          viewport: viewport,
          primaryControls: const [ScreenCopy.done],
        );
      }
      await tester.runAsync(rig.app.closeAccountReveal);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('untimed account QR shows no time-left pill', (tester) async {
    await tester.pumpWidget(_host(rig));
    await rig.reveal();
    await _pump(tester);

    expect(find.byKey(const ValueKey('qr-time-left')), findsNothing);
    expect(find.textContaining('Closes in'), findsNothing);
    await tester.runAsync(rig.app.closeAccountReveal);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('account metadata follows its QR controls with design room', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: '375-light',
      size: const Size(375, 812),
      textScale: 1,
      brightness: Brightness.light,
    ), safeArea: true);

    try {
      await rig.reveal();
      await tester.pumpWidget(_host(rig));
      await _pump(tester);
      final controls = find.widgetWithText(
        Pressable,
        ScreenCopy.scanNotWorking,
      );
      final metadata = find.byKey(const ValueKey('account-share-metadata'));
      expect(controls, findsOneWidget);
      expect(metadata, findsOneWidget);
      final heading = find.text(ScreenCopy.vaultQrCode);
      expect(heading, findsOneWidget);
      expect(
        find.ancestor(of: heading, matching: find.byType(Scrollable)),
        findsNothing,
      );
      final headingStyle = tester.widget<Text>(heading).style!;
      expect(headingStyle.fontSize, 17);
      expect(headingStyle.height, 22 / 17);
      final player = tester.widget<QrFramePlayer>(
        find.byType(QrFramePlayer).last,
      );
      expect(player.maxSide, 327);
      expect(
        tester.getSize(find.byKey(const ValueKey('qr-plate-square'))).width,
        inInclusiveRange(272, 327),
      );
      final rows = find.descendant(
        of: metadata,
        matching: find.byType(DetailRow),
      );
      expect(rows, findsWidgets);
      _expectNoDate();
      for (final row in rows.evaluate()) {
        for (final text in tester.widgetList<Text>(
          find.descendant(
            of: find.byWidget(row.widget),
            matching: find.byType(Text),
          ),
        )) {
          expect(text.style!.fontSize, 16);
          expect(text.style!.height, 22 / 16);
        }
      }
      final warning = find.byWidgetPredicate(
        (widget) =>
            widget is BadgeNote &&
            widget.text == ScreenCopy.accountQrAccessCaution,
      );
      final note = tester.widget<BadgeNote>(warning);
      expect(note.mark, isA<WarnMark>());
      expect(note.balanceText, isTrue);
      // Two rows fit as they are; with the timer they tighten.
      expect(
        tester.getTopLeft(warning).dy - tester.getBottomLeft(metadata).dy,
        12,
      );
      final mark = find.descendant(
        of: warning,
        matching: find.byType(WarnMark),
      );
      expect(
        find.descendant(of: mark, matching: find.byIcon(VaultIcons.warnFill)),
        findsOneWidget,
      );
      final filledMark = tester.widget<Icon>(
        find.descendant(of: mark, matching: find.byIcon(VaultIcons.warnFill)),
      );
      final markColors = Theme.of(tester.element(mark))
          .extension<VaultTheme>()!
          .colors;
      expect(filledMark.color, markColors.warn);
      final inkDisc = tester.widget<Container>(
        find.descendant(of: mark, matching: find.byType(Container)),
      );
      expect((inkDisc.decoration! as BoxDecoration).color, markColors.onWarn);
      expect(
        find.descendant(
          of: warning,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is DashedOutlinePainter,
          ),
        ),
        findsOneWidget,
      );
      expect(
        tester.getRect(metadata).top - tester.getRect(controls).bottom,
        greaterThanOrEqualTo(8),
      );
      expect(rig.presentation.begins, hasLength(1));
      expect(rig.presentation.ends, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(rig.app.closeAccountReveal);
    }
  });

  for (final viewport in captureViewports.where(
    (value) =>
        const {'390-light', '390-dark', '320-200-light'}.contains(value.name),
  )) {
    testWidgets('production account QR is untimed ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(_host(rig, boundaryKey: boundaryKey));
      await rig.reveal();
      await _pump(tester);

      final matrix = find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is QrMatrixPainter,
      );
      for (var frame = 0; frame < 8 && matrix.evaluate().isEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      expect(matrix, findsOneWidget);
      expect(find.byKey(const ValueKey('qr-time-left')), findsNothing);
      expect(find.textContaining('Closes in'), findsNothing);
      expect(
        find.byKey(const ValueKey('account-share-metadata')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await captureDesignSurface(
        tester,
        boundaryKey: boundaryKey,
        scenario: 'account-qr-untimed',
        viewport: viewport,
        primaryControls: const ['Done'],
        evidence: const {'publicSyntheticAccountQr': true},
      );
      await tester.runAsync(rig.app.closeAccountReveal);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
    'presentation begin failure closes and erases the exact account display',
    (tester) async {
      rig.presentation.onBegin = (_) async => throw StateError('begin failed');
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      final display = rig.app.accountDisplay!;
      final id = rig.account.reveals.single;
      await _pump(tester);
      expect(display.isClosed, isTrue);
      expect(rig.app.accountDisplayId, isNull);
      expect(rig.account.cancellations, [id]);
      expect(rig.presentation.begins, [id]);
      expect(rig.presentation.ends, [id]);
      expect(find.byType(QrFramePlayer), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'close before a pending begin reply never reveals the retired QR',
    (tester) async {
      final begin = Completer<void>();
      addTearDown(() {
        if (!begin.isCompleted) begin.complete();
      });
      rig.presentation.onBegin = (_) => begin.future;
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      await _pump(tester);
      final id = rig.account.reveals.single;
      final display = rig.app.accountDisplay!;
      await tester.runAsync(rig.app.closeAccountReveal);
      await _pump(tester);
      expect(display.isClosed, isTrue);
      expect(rig.app.accountDisplayId, isNull);
      begin.complete();
      await _pump(tester);
      expect(rig.presentation.ends, [id]);
      expect(rig.account.cancellations, [id]);
      expect(find.byType(QrFramePlayer), findsNothing);
    },
  );

  testWidgets(
    'a stale unavailable callback and late begin cannot close a replacement display',
    (tester) async {
      final oldBegin = Completer<void>();
      addTearDown(() {
        if (!oldBegin.isCompleted) oldBegin.complete();
      });
      rig.presentation.onBegin = (_) => oldBegin.future;
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      await _pump(tester);
      final oldId = rig.account.reveals.single;
      rig.presentation.onEnd = (id) async {
        if (id == oldId) throw StateError('retired lease end failed');
      };
      final staleUnavailable = tester
          .widget<QrPresentationSurface>(find.byType(QrPresentationSurface))
          .onUnavailable;
      await rig.app.closeAccountReveal(returnHome: false);
      await _pump(tester);
      rig.presentation.onBegin = (_) async {};
      await rig.reveal();
      await _pump(tester);
      final currentId = rig.account.reveals.last;
      final display = rig.app.accountDisplay!;
      expect(currentId, isNot(oldId));
      expect(find.byType(QrFramePlayer), findsOneWidget);
      staleUnavailable(const NativeFailure('qr_presentation_unconfirmed'));
      oldBegin.complete();
      await _pump(tester);
      expect(rig.app.accountDisplayId, currentId);
      expect(display.isClosed, isFalse);
      expect(rig.account.cancellations, [oldId]);
      expect(rig.presentation.begins, [oldId, currentId]);
      expect(rig.presentation.ends, [oldId]);
      expect(find.byType(QrFramePlayer), findsOneWidget);
      await tester.runAsync(rig.app.closeAccountReveal);
      await _pump(tester);
    },
  );

  testWidgets(
    'parent background cleanup ends presentation without reopening the account QR',
    (tester) async {
      rig.presentation.onBegin = (id) async {
        if (rig.app.accountDisplayId != id) throw StateError('retired owner');
      };
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      await _pump(tester);
      await tester.tap(find.byKey(const ValueKey('qr-plate-square')));
      await _pump(tester);
      final close = vaultControl(VaultSemanticIds.qrCloseFullscreen);
      expect(close, findsOneWidget);
      final id = rig.account.reveals.single;
      final display = rig.app.accountDisplay!;
      final entry = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => entry.future;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await _pump(tester);
      expect(close, findsNothing);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      rig.walletSelections.retire(1);
      expect(rig.app.accountDisplayId, isNull);
      expect(display.isClosed, isTrue);
      await _pump(tester);
      expect(close, findsNothing);
      expect(find.byType(ExpandableQrPlate, skipOffstage: false), findsNothing);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await tester.runAsync(() async {
        while (rig.vault.authenticatedInspections < 2) {
          await Future<void>.delayed(Duration.zero);
        }
      });
      await tester.pump();
      expect(rig.app.stage, AppStage.loading);
      expect(rig.app.homeAccountLabel, isNull);
      expect(find.byType(QrFramePlayer), findsNothing);
      entry.complete(VaultEntryOpened(_lockedInventory()));
      await tester.runAsync(() async {
        while (rig.app.stage != AppStage.shell || rig.app.inventoryBusy) {
          await Future<void>.delayed(Duration.zero);
        }
      });
      await _pump(tester);
      expect(rig.presentation.acquired, [id]);
      expect(rig.presentation.begins, everyElement(id));
      expect(rig.presentation.ends, isNotEmpty);
      expect(rig.presentation.ends, everyElement(id));
      expect(rig.account.cancellations, [id]);
      expect(find.byType(QrFramePlayer), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(rig.vault.walletLocks, 0);
      expect(rig.vault.authenticatedInspections, 2);
    },
  );

  testWidgets(
    'presentation end failure conceals the QR and closes the matching account owner',
    (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      rig.presentation.onEnd = (_) async => throw StateError('end failed');
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: rig.app,
            builder: (_, _) => AccountScreen(
              controller: rig.app,
              presentationService: rig.presentation,
            ),
          ),
        ),
      );
      await rig.reveal();
      await _pump(tester);
      final id = rig.account.reveals.single;
      final display = rig.app.accountDisplay!;
      unawaited(
        navigator.currentState!.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Covered')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(display.isClosed, isTrue);
      expect(rig.app.accountDisplayId, isNull);
      expect(rig.account.cancellations, [id]);
      expect(rig.presentation.ends, [id]);
      expect(find.byType(QrFramePlayer, skipOffstage: false), findsNothing);
    },
  );

  testWidgets('a closed display never publishes its native presentation id', (
    tester,
  ) async {
    await rig.reveal();
    final id = rig.account.reveals.single;
    expect(rig.app.accountDisplayId, id);
    rig.app.accountDisplay!.close();
    expect(rig.app.accountDisplayId, isNull);
    await tester.pumpWidget(_host(rig));
    await _pump(tester);
    expect(rig.presentation.begins, isEmpty);
    expect(find.byType(QrFramePlayer), findsNothing);
    await tester.runAsync(rig.app.closeAccountReveal);
    await _pump(tester);
  });
}
