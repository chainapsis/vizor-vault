import 'package:vizor_vault/core/qr/qr_lifetime.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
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
import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

const _created = VaultSetupMetadata(
  origin: VaultSetupOrigin.created,
  month: '2026-10',
  session: '0100000000000000',
  network: PresentationNetwork.testnet,
);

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

void _expectCreated(String? month) {
  final row = find.byKey(const ValueKey('account-created'));
  expect(row, month == null ? findsNothing : findsOneWidget);
  for (final text in ['Created', ?month]) {
    expect(find.text(text), month == null ? findsNothing : findsOneWidget);
  }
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
    account.onReveal = () async =>
        AccountDisplay.fromNative(fixture(), lifetime: lifetime);
    app = AppController(
      signer,
      passphraseService: passphrase,
      vaultService: vault,
      accountService: account,
      accountNow: () => now,
      walletSelectionEvents: walletSelections,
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
  final walletSelections = RecordingWalletSelectionEvents();
  Duration now = Duration.zero;
  QrLifetime lifetime = const TimedQrLifetime(Duration(seconds: 120));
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
    messenger.setMockMethodCallHandler(channel, null);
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

  for (final (size, timed) in [
    (const Size(375, 812), false),
    (const Size(412, 915), false),
    (const Size(375, 812), true),
    (const Size(412, 915), true),
  ]) {
    testWidgets(
      'account help keeps plate and guidance fixed at $size timed=$timed',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size
          ..padding = const FakeViewPadding(top: 47, bottom: 34)
          ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.reset);
        final rig = _Rig();
        addTearDown(rig.dispose);
        if (!timed) rig.lifetime = const UntimedQrLifetime();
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
        if (!timed) expect(metadataRect.top - slotRect.bottom, 8);
        final helpButton = find.ancestor(
          of: find.text(ScreenCopy.scanNotWorking),
          matching: find.byType(TextButton),
        );
        expect(tester.getRect(helpButton).height, greaterThanOrEqualTo(44));
        expect(plateRect.width, inInclusiveRange(272, 327));
        if (!timed) {
          expect(plateRect.width, inInclusiveRange(272, 327));
          expect(
            tester
                .state<ScrollableState>(find.byType(Scrollable))
                .position
                .maxScrollExtent,
            0,
          );
        }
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
          if (!timed) expect(metadataRect.top - control.bottom, 8);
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
      },
    );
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
          final rig = _Rig()..lifetime = const UntimedQrLifetime();
          addTearDown(rig.dispose);
          await rig.open();
          rig.app.setupMetadata = VaultSetupMetadata(
            origin: imported
                ? VaultSetupOrigin.restored
                : VaultSetupOrigin.created,
            month: '2026-05',
            network: PresentationNetwork.mainnet,
            session: WalletSelectionController.latest,
          );
          rig.app.setupMetadataKnown = true;
          await rig.reveal();
          await tester.pumpWidget(_host(rig));
          await _pump(tester);
          _expectRows([
            (ScreenCopy.networkLabel, ScreenCopy.zcashMainnet),
            if (!imported) (ScreenCopy.vaultCreated, 'May 2026'),
          ]);
          _expectCreated(imported ? null : 'May 2026');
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
            expect(pause.center.dx, closeTo(viewport.size.width / 2, 0.01));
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
        final button = vaultControl(VaultSemanticIds.accountExportApprove);
        if (scale <= 1.05) {
          final warning = tester.getRect(find.text(_connectWarning));
          expect(warning.top, greaterThanOrEqualTo(47 + 74));
          expect(warning.bottom, lessThanOrEqualTo(tester.getRect(button).top));
        }
        rig.account.onReveal = () =>
            Future.error(const NativeFailure('vault_unavailable'));
        await tester.tap(button);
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
  testWidgets('timed account QR places time-left directly after its plate', (
    tester,
  ) async {
    configureCaptureViewport(tester, (
      name: '375-105-light',
      size: const Size(375, 812),
      textScale: 1.05,
      brightness: Brightness.light,
    ), safeArea: true);
    await rig.reveal();
    await tester.pumpWidget(_host(rig));
    await tester.pump(const Duration(milliseconds: 300));
    final plate = tester.getRect(find.byType(QrFramePlayer).last);
    final time = tester.getRect(find.byType(QrTimeLeftPill));
    final qrCard = tester.getRect(find.byType(QrPresentationSurface));
    // The help control's tap area is the gap on a screen this short.
    expect(time.top, closeTo(qrCard.bottom, .01));
    expect(time.top, greaterThanOrEqualTo(plate.bottom));
    expect(
      time.bottom,
      lessThanOrEqualTo(
        tester
            .getRect(find.byKey(const ValueKey('account-primary-action-dock')))
            .top,
      ),
    );
    expect(tester.takeException(), isNull);
    await rig.app.closeAccountReveal();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('Connect offers one labelled account disclosure action', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(_host(rig));
      await tester.pumpAndSettle();
      final node = tester.getSemantics(
        find.bySemanticsIdentifier(VaultSemanticIds.accountExportApprove),
      );
      final data = node.getSemanticsData();
      expect(data.identifier, VaultSemanticIds.accountExportApprove);
      expect(data.label, 'Show account QR');
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(rig.account.reveals, isEmpty);
      tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.tap,
      );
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
        find.bySemanticsIdentifier(VaultSemanticIds.reviewDetails),
        findsNothing,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.accountExportHowToConnect),
        findsNothing,
      );
      for (final label in [
        'Go to Import account › Connect Vizor Vault.',
        'Tap Show account QR below.',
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
    final step = find.text('Tap Show account QR below.');
    await tester.ensureVisible(step);
    expect(step.hitTestable(), findsOneWidget);
    expect(find.text('Show account QR').hitTestable(), findsOneWidget);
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
    for (final (name, metadata, created) in [
      ('created on this phone', _created, 'October 2026'),
      (
        'created in an unknown month',
        const VaultSetupMetadata(
          origin: VaultSetupOrigin.created,
          month: null,
          session: '0100000000000000',
          network: PresentationNetwork.testnet,
        ),
        null,
      ),
      (
        'restored',
        const VaultSetupMetadata(
          origin: VaultSetupOrigin.restored,
          month: '2024-01',
          session: '0100000000000000',
          network: PresentationNetwork.testnet,
        ),
        null,
      ),
      (
        'of unknown origin',
        const VaultSetupMetadata(
          origin: null,
          month: '2026-10',
          session: '0100000000000000',
          network: PresentationNetwork.testnet,
        ),
        null,
      ),
      ('without metadata', null, null),
    ]) {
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
          rig.app.setupMetadata = metadata;
          rig.app.setupMetadataKnown = true;
          await tester.pumpWidget(_host(rig));
          await tester.pumpAndSettle();
          expect(find.text('Share viewing access'), findsNothing);
          final show = find.text('Show account QR');
          expect(show.hitTestable(), findsOneWidget);
          expect(find.text(_connectWarning), findsOneWidget);
          expect(
            find.text('Go to Import account › Connect Vizor Vault.'),
            findsOneWidget,
          );
          expect(find.text('Tap Show account QR below.'), findsOneWidget);
          expect(find.text('Scan the QR.'), findsOneWidget);
          final authenticatedReads = rig.vault.authenticatedInspections;
          expect(rig.account.reveals, isEmpty);
          expect(rig.presentation.begins, isEmpty);
          await tester.tap(show);
          await _pump(tester);
          expect(rig.vault.authenticatedInspections, authenticatedReads);
          _expectCreated(created);
          expect(
            find.text(
              'In your wallet app, choose to connect Vizor Vault, then scan this code.',
            ),
            findsNothing,
          );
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
          expect(rig.app.hasTimedAccountDisplay, isTrue);
          // Timed and untimed exports use the same navigation heading.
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
  for (final (kind, timed, side) in [
    ('created', false, 327.0),
    ('created', true, 302.0),
    ('restored', false, 327.0),
    ('restored', true, 327.0),
    ('hidden', false, 327.0),
    ('hidden', true, 327.0),
  ]) {
    for (final (nativeNetwork, label) in [
      (1, ScreenCopy.zcashMainnet),
      (2, ScreenCopy.zcashTestnet),
    ]) {
      testWidgets('a 375x812 QR keeps its size: $kind timed=$timed $label', (
        tester,
      ) async {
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
        if (!timed) rig.lifetime = const UntimedQrLifetime();
        if (kind == 'hidden') {
          rig.passphrase.selected = WalletContextKind.passphrase;
        }
        await rig.open();
        rig.app.setupMetadata = VaultSetupMetadata(
          origin: kind == 'restored'
              ? VaultSetupOrigin.restored
              : VaultSetupOrigin.created,
          month: '2026-05',
          network: nativeNetwork == 1
              ? PresentationNetwork.mainnet
              : PresentationNetwork.testnet,
          session: WalletSelectionController.latest,
        );
        rig.app.setupMetadataKnown = true;
        await rig.reveal();
        await tester.pumpWidget(_host(rig));
        await _pump(tester);
        _expectRows([
          (ScreenCopy.networkLabel, label),
          if (kind == 'created') (ScreenCopy.vaultCreated, 'May 2026'),
        ]);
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

  for (final (name, session, network, hidden) in [
    (
      'the selected vault',
      _created.session,
      PresentationNetwork.testnet,
      false,
    ),
    ('another vault', '0200000000000000', PresentationNetwork.testnet, false),
    ('another network', _created.session, PresentationNetwork.mainnet, false),
    ('a hidden vault', _created.session, PresentationNetwork.testnet, true),
  ]) {
    testWidgets('account QR dates only the selected vault: $name', (
      tester,
    ) async {
      if (hidden) {
        await rig.dispose();
        rig = _Rig()..passphrase.selected = WalletContextKind.passphrase;
        await rig.open();
      }
      expect(rig.app.hasPassphraseWallet, hidden);
      rig.app.setupMetadata = VaultSetupMetadata(
        origin: _created.origin,
        month: _created.month,
        session: session,
        network: network,
      );
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      await _pump(tester);
      expect(
        find.byKey(const ValueKey('account-share-metadata')),
        findsOneWidget,
      );
      _expectCreated(name == 'the selected vault' ? 'October 2026' : null);
      await tester.runAsync(rig.app.closeAccountReveal);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'account QR uses its exact revealed id only after the display lease is acquired',
    (tester) async {
      rig.app.connectionIntroductionPending = true;
      rig.app.setupMetadata = const VaultSetupMetadata(
        origin: VaultSetupOrigin.created,
        month: '2026-10',
        session: '0100000000000000',
        network: PresentationNetwork.testnet,
      );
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
      tester.semantics.tap(
        vaultSemanticsControl(VaultSemanticIds.accountExportApprove),
      );
      await _pump(tester);
      expect(rig.app.accountDisplayId, isNull);
      expect(rig.account.reveals, hasLength(1));
      expect(rig.presentation.begins, isEmpty);

      reveal.complete(
        AccountDisplay.fromNative(
          fixture(),
          lifetime: const TimedQrLifetime(Duration(seconds: 120)),
        ),
      );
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

  testWidgets(
    'timed account QR shows the captured deadline and clamps overdue copy without announcements',
    (tester) async {
      final semantics = tester.ensureSemantics();
      rig.app.setupMetadata = const VaultSetupMetadata(
        origin: VaultSetupOrigin.restored,
        month: '2024-01',
        session: '0100000000000000',
        network: PresentationNetwork.testnet,
      );
      await tester.pumpWidget(_host(rig));
      await rig.reveal();
      await _pump(tester);

      final scope = find.byKey(const ValueKey('account-share-metadata'));
      final pill = find.byKey(const ValueKey('qr-time-left'));
      expect(scope, findsOneWidget);
      expect(find.text('Closes in 2:00'), findsOneWidget);
      expect(tester.getRect(pill).top, lessThan(tester.getRect(scope).top));
      var data = tester.getSemantics(pill).getSemanticsData();
      expect(data.value, 'Closes in 2:00');
      expect(data.flagsCollection.isLiveRegion, isFalse);

      rig.now = const Duration(seconds: 61);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Closes in 0:59'), findsOneWidget);
      expect(rig.app.accountDisplayRemaining, const Duration(seconds: 59));

      rig.now = const Duration(milliseconds: 119500);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Closes in 0:01'), findsOneWidget);

      rig.now = const Duration(seconds: 121);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Closes in 0:00'), findsOneWidget);
      expect(rig.app.accountDisplayRemaining, Duration.zero);
      await tester.pump(const Duration(seconds: 1));
      data = tester.getSemantics(pill).getSemanticsData();
      expect(data.value, 'Closes in 0:00');
      expect(data.flagsCollection.isLiveRegion, isFalse);
      await tester.runAsync(rig.app.closeAccountReveal);
      await tester.pumpWidget(const SizedBox());
      semantics.dispose();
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
            throw MissingPluginException();
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await rig.dispose();
      rig = _Rig()..lifetime = const UntimedQrLifetime();
      await rig.open();
      final boundary = GlobalKey();
      await tester.pumpWidget(_host(rig, boundaryKey: boundary));
      await rig.reveal();
      await _pump(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('account-share-metadata')),
          matching: find.text('Vault 1'),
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
    rig.lifetime = const UntimedQrLifetime();
    await tester.pumpWidget(_host(rig));
    await rig.reveal();
    await _pump(tester);

    expect(rig.app.hasTimedAccountDisplay, isFalse);
    expect(find.byKey(const ValueKey('qr-time-left')), findsNothing);
    expect(find.textContaining('Closes in'), findsNothing);
    await tester.runAsync(rig.app.closeAccountReveal);
    await tester.pumpWidget(const SizedBox());
  });

  for (final timed in [false, true]) {
    testWidgets(
      'account metadata follows its QR controls with design room $timed',
      (tester) async {
        configureCaptureViewport(tester, (
          name: '375-light',
          size: const Size(375, 812),
          textScale: 1,
          brightness: Brightness.light,
        ), safeArea: true);
        if (!timed) rig.lifetime = const UntimedQrLifetime();
        rig.app.setupMetadata = _created;
        try {
          await rig.reveal();
          await tester.pumpWidget(_host(rig));
          await _pump(tester);
          final controls = find.widgetWithText(
            TextButton,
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
          _expectCreated('October 2026');
          for (final row in rows.evaluate()) {
            for (final text in tester.widgetList<Text>(
              find.descendant(
                of: find.byWidget(row.widget),
                matching: find.byType(Text),
              ),
            )) {
              expect(text.style!.fontSize, 17);
              expect(text.style!.height, 24 / 17);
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
          // Three rows tighten on a screen this short.
          expect(
            tester.getTopLeft(warning).dy - tester.getBottomLeft(metadata).dy,
            6,
          );
          final mark = find.descendant(
            of: warning,
            matching: find.byType(WarnMark),
          );
          expect(
            find.descendant(
              of: mark,
              matching: find.byIcon(VaultIcons.warnFill),
            ),
            findsOneWidget,
          );
          final filledMark = tester.widget<Icon>(
            find.descendant(
              of: mark,
              matching: find.byIcon(VaultIcons.warnFill),
            ),
          );
          final markColors = Theme.of(tester.element(mark))
              .extension<VaultTheme>()!
              .colors;
          expect(filledMark.color, markColors.warn);
          final inkDisc = tester.widget<Container>(
            find.descendant(of: mark, matching: find.byType(Container)),
          );
          expect(
            (inkDisc.decoration! as BoxDecoration).color,
            markColors.onWarn,
          );
          expect(
            find.descendant(
              of: warning,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is CustomPaint &&
                    widget.painter is DashedOutlinePainter,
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
      },
    );
  }

  for (final viewport in captureViewports.where(
    (value) =>
        const {'390-light', '390-dark', '320-200-light'}.contains(value.name),
  )) {
    testWidgets('account QR timer design ${viewport.name}', (tester) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final boundaryKey = GlobalKey();
      rig.app.setupMetadata = const VaultSetupMetadata(
        origin: VaultSetupOrigin.created,
        month: '2026-10',
        session: '0100000000000000',
        network: PresentationNetwork.testnet,
      );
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
      if (viewport.textScale > 1) {
        await tester.ensureVisible(find.byKey(const ValueKey('qr-time-left')));
        await tester.pump();
      }

      expect(find.text('Closes in 2:00'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('account-share-metadata')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await captureDesignSurface(
        tester,
        boundaryKey: boundaryKey,
        scenario: 'account-qr-time-left',
        viewport: viewport,
        primaryControls: const ['Done'],
        evidence: const {
          'publicSyntheticAccountQr': true,
          'timedLifetimeSeconds': 120,
          'clockSource': 'injected AppController account clock',
        },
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
      final id = rig.account.reveals.single;
      final display = rig.app.accountDisplay!;
      final entry = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => entry.future;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      rig.walletSelections.retire(1);
      expect(rig.app.accountDisplayId, isNull);
      expect(display.isClosed, isTrue);
      await _pump(tester);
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
      expect(rig.vault.walletLocks, 1);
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
