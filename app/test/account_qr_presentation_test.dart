import 'package:vault/data/qr_lifetime.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/wallet_selection_session.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/qr_frame_player.dart';
import 'package:vault/ui/scroll_affordance.dart';
import 'package:vault/ui/qr_presentation_surface.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_sheet.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'account_service_test.dart' show fixture;
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';

class _Presentation implements QrPresentationService {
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
      passphraseService: PassphraseFake(),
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

VaultInventory _lockedInventory() => VaultInventory.fromNative({
  'version': 1,
  'state': VaultState.locked.name,
  'profile': RecoveryProfile.androidStrongBox.wireId,
  'recoveryEligible': true,
});

void main() {
  testWidgets('density cycles restart without reacquiring the account lease', (
    tester,
  ) async {
    final rig = _Rig();
    rig.account.onReveal = () async {
      final display = fixture();
      final frame = (display['frames'] as List).single;
      display['coarserFrames'] = [List.filled(2, frame), List.filled(4, frame)];
      return AccountDisplay.fromNative(display, lifetime: rig.lifetime);
    };
    await rig.open();
    await rig.reveal();
    await tester.pumpWidget(_host(rig));
    await _pump(tester);
    final fallback = find.text('Scan not working?');
    expect(fallback, findsOneWidget);
    await tester.ensureVisible(fallback);
    await tester.tap(fallback);
    await _pump(tester);
    expect(find.text('Part 1 of 2'), findsOneWidget);
    await tester.ensureVisible(fallback);
    await tester.tap(fallback);
    await _pump(tester);
    expect(find.text('Part 1 of 4'), findsOneWidget);
    expect(fallback, findsNothing);
    expect(rig.presentation.begins, hasLength(1));
    expect(rig.presentation.ends, isEmpty);

    final display = rig.app.accountDisplay!;
    await tester.pumpWidget(const SizedBox.shrink());
    await rig.dispose();
    expect(
      display.coarserFrames
          .expand((frames) => frames)
          .every((frame) => frame.isClosed),
      isTrue,
    );
  });

  for (final (size, timed) in [
    (const Size(375, 812), false),
    (const Size(393, 852), false),
    (const Size(375, 812), true),
    (const Size(393, 852), true),
  ]) {
    testWidgets('all account densities fit at $size, timed: $timed', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.reset);
      final rig = _Rig();
      addTearDown(rig.dispose);
      if (!timed) rig.lifetime = const UntimedQrLifetime();
      rig.account.onReveal = () async {
        final display = fixture();
        final frame = (display['frames'] as List).single;
        display['coarserFrames'] = [
          List.filled(2, frame),
          List.filled(4, frame),
        ];
        return AccountDisplay.fromNative(display, lifetime: rig.lifetime);
      };
      await rig.open();
      await rig.reveal();
      await tester.pumpWidget(_host(rig));
      await _pump(tester);

      final scrollable = find.byType(Scrollable);
      final start = find.byKey(const ValueKey('account-wallet-start'));
      final caution = find.text(ScreenCopy.accountQrAccessCaution);
      final fallback = find.text(ScreenCopy.scanNotWorking);
      final plate = find.byKey(const ValueKey('qr-plate-square'));
      final initialPlateSize = tester.getSize(plate);
      if (!timed) expect(initialPlateSize, const Size.square(313));
      for (var level = 0; level < 3; level++) {
        expect(
          tester.getSize(plate),
          initialPlateSize,
          reason: 'density $level',
        );
        final viewport = tester.getRect(scrollable);
        expect(
          tester.getRect(start).bottom,
          lessThanOrEqualTo(viewport.bottom),
        );
        expect(
          tester.getRect(caution).bottom,
          lessThanOrEqualTo(viewport.bottom),
        );
        final position = tester.state<ScrollableState>(scrollable).position;
        expect(position.maxScrollExtent, 0, reason: 'density $level');
        if (level > 0) {
          final pause = find.byKey(const ValueKey('qr-frame-play-pause'));
          final next = find.byKey(const ValueKey('qr-frame-next'));
          expect(find.bySemanticsLabel(ScreenCopy.pauseQr), findsOneWidget);
          expect(find.bySemanticsLabel(ScreenCopy.nextFrame), findsOneWidget);
          expect(tester.getSize(pause).shortestSide, greaterThanOrEqualTo(48));
          expect(tester.getSize(next).shortestSide, greaterThanOrEqualTo(48));
          await tester.tap(pause);
          await tester.tap(next);
          await _pump(tester);
          expect(find.text('Part 2 of ${1 << level}'), findsOneWidget);
          expect(tester.getSize(plate), initialPlateSize);
        }
        if (level < 2) {
          await tester.tap(fallback);
          await _pump(tester);
          expect(find.text('Part 1 of ${2 << level}'), findsOneWidget);
        }
      }
      expect(fallback, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _Rig rig;

  setUpAll(loadCaptureFonts);

  setUp(() async {
    WalletSelectionSession.observe('0100000000000000');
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
          final warning = tester.getRect(
            find.text(ScreenCopy.viewingAccessWarning),
          );
          expect(warning.top, greaterThanOrEqualTo(47 + 74));
          expect(warning.bottom, lessThanOrEqualTo(tester.getRect(button).top));
        }
        rig.account.onReveal = () =>
            Future.error(const NativeFailure('vault_unavailable'));
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(rig.account.reveals, hasLength(1));
        final failure = find.byKey(const ValueKey('account-reveal-status'));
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
    expect(time.top - plate.bottom, inInclusiveRange(8, 24));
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
  testWidgets('Connect Details identifier owns one labelled button action', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(_host(rig));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(ScreenCopy.details));
      await tester.pumpAndSettle();
      final node = tester.getSemantics(
        find.bySemanticsIdentifier(VaultSemanticIds.reviewDetails),
      );
      final data = node.getSemanticsData();
      expect(data.identifier, VaultSemanticIds.reviewDetails);
      expect(data.label, ScreenCopy.details);
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      tester.binding.renderViews.single.owner!.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.tap,
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.accountExportHowToConnect),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('Connect details and its how-to row do not share an identifier', (
    tester,
  ) async {
    await tester.pumpWidget(_host(rig));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(ScreenCopy.details));
    await tester.tap(find.text(ScreenCopy.details));
    await tester.pumpAndSettle();
    final details = find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.identifier == VaultSemanticIds.reviewDetails,
      skipOffstage: false,
    );
    expect(details, findsOneWidget);
    expect(
      find.bySemanticsIdentifier(VaultSemanticIds.accountExportHowToConnect),
      findsOneWidget,
    );
  });

  testWidgets(
    'How to connect names the reveal button and explicitly says to scan it',
    (tester) async {
      await tester.pumpWidget(_host(rig));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(ScreenCopy.details));
      await tester.tap(find.text(ScreenCopy.details));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(ScreenCopy.howToConnect));
      await tester.tap(find.text(ScreenCopy.howToConnect));
      await tester.pumpAndSettle();
      expect(
        find.text("Tap “I'm ready, show my QR code”, then scan it."),
        findsOneWidget,
      );
      expect(rig.account.reveals, isEmpty);
    },
  );

  for (final viewport in <CaptureViewport>[
    captureViewports.firstWhere((v) => v.name == '390-light'),
    (
      name: '375-light',
      size: Size(375, 812),
      textScale: 1,
      brightness: Brightness.light,
    ),
  ]) {
    for (final entry in [
      (
        const VaultSetupMetadata(
          origin: VaultSetupOrigin.created,
          month: '2026-10',
          session: '0100000000000000',
          network: PresentationNetwork.testnet,
        ),
        'Set the wallet start to October 2026 or earlier.',
        'Wallet start: October 2026 or earlier',
      ),
      (
        const VaultSetupMetadata(
          origin: VaultSetupOrigin.restored,
          month: '2024-01',
          session: '0100000000000000',
          network: PresentationNetwork.testnet,
        ),
        'Set the wallet start to the wallet’s original date. If you don’t know it, pick an earlier date, not January 2024.',
        'Wallet start: its original date, not January 2024',
      ),
      (
        null,
        ScreenCopy.unknownWalletStart,
        ScreenCopy.unknownWalletStartSummary,
      ),
    ]) {
      testWidgets(
        'Connect preserves viewing details and QR wallet-start guidance for ${entry.$1?.origin?.name ?? "unknown"} metadata at ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          if (viewport.size.width == 375) {
            tester.view.padding = const FakeViewPadding(top: 50, bottom: 34);
            tester.view.viewPadding = const FakeViewPadding(
              top: 50,
              bottom: 34,
            );
          }
          rig.app.setupMetadata = entry.$1;
          rig.app.setupMetadataKnown = true;
          await tester.pumpWidget(_host(rig));
          await tester.pumpAndSettle();
          expect(find.text('Share viewing access'), findsNothing);
          expect(
            find.text("I'm ready, show my QR code").hitTestable(),
            findsOneWidget,
          );
          await tester.ensureVisible(find.text(ScreenCopy.details));
          await tester.tap(find.text(ScreenCopy.details));
          await tester.pumpAndSettle();
          expect(
            find.text(ScreenCopy.viewingAccessCapabilities),
            findsOneWidget,
          );
          expect(find.text(ScreenCopy.viewingAccessPayments), findsOneWidget);
          expect(
            find.text(ScreenCopy.viewingAccessPublicAddresses),
            findsOneWidget,
          );
          expect(
            find.text(ScreenCopy.viewingAccessCannotSpend),
            findsOneWidget,
          );
          expect(find.text(ScreenCopy.viewingAccessWarning), findsNWidgets(2));
          expect(find.text('Details'), findsWidgets);
          expect(rig.account.reveals, isEmpty);
          expect(find.text(ScreenCopy.accountLabel), findsOneWidget);
          expect(find.text(ScreenCopy.networkLabel), findsOneWidget);
          await tester.ensureVisible(find.text(ScreenCopy.howToConnect));
          await tester.tap(find.text(ScreenCopy.howToConnect));
          await tester.pumpAndSettle();
          expect(find.text(ScreenCopy.connectChooseVault), findsOneWidget);
          expect(
            find.descendant(
              of: find.byType(VaultFloatingSheet).last,
              matching: find.text(ScreenCopy.connectScanQr),
            ),
            findsOneWidget,
          );
          expect(find.text(entry.$2), findsOneWidget);
          expect(find.text(ScreenCopy.connectConfirmAccount), findsOneWidget);
          expect(
            find.text(ScreenCopy.walletStartEarlierFootnote),
            findsOneWidget,
          );
          expect(rig.account.reveals, isEmpty);
          expect(rig.presentation.begins, isEmpty);
          await tester.tap(find.byTooltip('Close').last);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Close').last);
          await tester.pumpAndSettle();
          await rig.reveal();
          await _pump(tester);
          expect(find.byKey(const ValueKey('account-birthdate')), findsNothing);
          expect(rig.app.accountDisplay!.walletStartHeight, isNull);
          expect(
            find.byKey(const ValueKey('account-wallet-start')),
            findsOneWidget,
          );
          expect(find.text(entry.$3), findsOneWidget);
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
          expect(player.maxSide, 313);
          expect(player.platePadding, 20);
          expect(player.quietZoneInPlate, isTrue);
          final plate = tester.getRect(
            find.byKey(const ValueKey('qr-plate-square')),
          );
          final matrix = tester.getRect(
            find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is QrMatrixPainter,
            ),
          );
          expect(plate.width, closeTo(313, .001));
          expect(plate.height, closeTo(313, .001));
          expect(matrix.width, closeTo(273, .001));
          expect(matrix.height, closeTo(273, .001));
          expect(matrix.left - plate.left, 20);
          final viewportRect = tester.getRect(
            find.byType(ScrollAffordance).first,
          );
          expect(plate.top, closeTo(viewportRect.top + 42, .1));
          expect(find.text(ScreenCopy.accountQrAccessCaution), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.runAsync(rig.app.closeAccountReveal);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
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
      await tester.ensureVisible(find.text(ScreenCopy.details));
      await tester.tap(find.text(ScreenCopy.details));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Tracks public receiving and refund addresses'),
        findsOneWidget,
      );
      expect(rig.app.accountDisplayId, isNull);
      expect(rig.presentation.begins, isEmpty);
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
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
      expect(find.byTooltip('Close account QR'), findsOneWidget);
      expect(tester.widget<AppBar>(find.byType(AppBar)).actions, isNotNull);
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

      final scope = find.textContaining('Account 0 · ');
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
      expect(find.textContaining('Account 0 · '), findsOneWidget);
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
