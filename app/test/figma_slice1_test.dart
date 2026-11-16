import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

import 'dart:ui' show SemanticsAction;

import 'package:flutter/rendering.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/shared_scan_layout.dart';
import 'package:vault/ui/vault_icon.dart';
import 'package:vault/ui/welcome_screen.dart';
import 'package:vault/ui/task_components.dart';

import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/scan_progress_bar.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

import 'support/design_capture.dart';

class _IntroductionApp extends AppController {
  _IntroductionApp(
    super.signer, {
    required super.vaultService,
    required super.passphraseService,
    required super.networkService,
    required super.accountDisplayNameStore,
    required super.accountAvatarStore,
  });
  int completedSetups = 0;
  @override
  int get setupCompletionSerial => completedSetups;
  @override
  bool get setupCompletedFirstWallet => completedSetups == 1;
  void completePublicSetupEvent() {
    completedSetups++;
    recoveryMessage = AppMessage.setupCompleted;
    notifyListeners();
  }
}

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets('migrated permission card uses a 50 point primary', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedScanPresentation(
          camera: const ColoredBox(color: Colors.grey),
          message: 'Allow camera access to scan.',
          permissionRequired: true,
          bottomNavigationBar: VaultButton(
            label: 'Open Settings',
            onPressed: () {},
          ),
          onCancel: () async {},
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.getSize(find.byType(FilledButton)).height, 50);
  });

  testWidgets('large Home tiles stack without splitting control words', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 740);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: HomePresentation(
            header: const SizedBox(height: 48),
            network: const Text('Zcash mainnet'),
            connect: HomeActionTile(
              label: 'Connect wallet',
              icon: VaultGlyph.link,
              onTap: () {},
              identifier: 'connect',
            ),
            receive: HomeActionTile(
              label: 'Check address',
              icon: VaultGlyph.shieldCheck,
              onTap: () {},
              identifier: 'receive',
            ),
            scan: HomeDialButton(
              label: 'Scan Request',
              identifier: 'scan',
              onTap: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(
      t.getRect(find.byKey(const ValueKey('receive'))).top,
      greaterThanOrEqualTo(
        t.getRect(find.byKey(const ValueKey('connect'))).bottom + 11,
      ),
    );
    for (final title in ['Connect wallet', 'Check address']) {
      final paragraph = t.renderObject<RenderParagraph>(find.text(title));
      for (final match in RegExp(r'\S+').allMatches(title)) {
        expect(
          paragraph.getBoxesForSelection(
            TextSelection(baseOffset: match.start, extentOffset: match.end),
          ),
          hasLength(1),
          reason: 'Whole control word ${match.group(0)}',
        );
      }
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('large draft headings keep every word on one line', (t) async {
    t.view.physicalSize = const Size(320, 740);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    for (final (screen, title) in <(Widget, String)>[
      (WelcomeScreen(onCreate: () {}, onRestore: () {}), 'Vault in your hands'),
      (
        Scaffold(
          body: HomePresentation(
            header: const SizedBox(height: 48),
            network: const Text('Zcash mainnet'),
            connect: const Text('Connect wallet'),
            receive: const Text('Check address'),
            firstRun: true,
            onDismissIntroduction: () {},
            scan: HomeDialButton(
              label: 'Scan Request',
              identifier: 'scan',
              onTap: () {},
            ),
          ),
        ),
        'Welcome\nto the Vizor Vault',
      ),
      (
        SharedScanPresentation(
          camera: const ColoredBox(color: Colors.grey),
          message: 'Existing status',
          onCancel: () async {},
        ),
        'Scan Request',
      ),
    ]) {
      await t.pumpWidget(
        MaterialApp(theme: buildAppTheme(Brightness.light), home: screen),
      );
      await t.pumpAndSettle();
      final paragraph = t.renderObject<RenderParagraph>(find.text(title));
      for (final match in RegExp(r'\S+').allMatches(title)) {
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: match.start, extentOffset: match.end),
        );
        expect(
          boxes,
          hasLength(1),
          reason: 'Whole word ${match.group(0)} in $title',
        );
      }
      expect(t.takeException(), isNull);
    }
  });

  testWidgets(
    'setup event shows the introduction once without dropping its status',
    (t) async {
      t.view.physicalSize = const Size(393, 852);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final signer = VaultController(CustodyObservationNative());
      final app = _IntroductionApp(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
        networkService: RemovalNetworkService(),
        accountDisplayNameStore: EditorStore(),
        accountAvatarStore: MemoryAvatarStore(),
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await t.pumpAndSettle();
      expect(app.stage, AppStage.shell);
      final intro = find.textContaining('Welcome\nto the Vizor Vault');
      expect(intro, findsNothing);
      app.completePublicSetupEvent();
      await t.pumpAndSettle();
      expect(intro, findsOneWidget);
      expect(
        find.byKey(const ValueKey('home-introduction-cutout')),
        findsOneWidget,
      );
      final dial = find.byKey(const ValueKey('vault.action.scan_request'));
      await t.tapAt(t.getRect(dial).center);
      await t.pumpAndSettle();
      expect(intro, findsNothing);
      expect(
        app.stage,
        AppStage.shell,
        reason: 'The dismissing tap does not start a scan.',
      );
      expect(
        find.text('Vault setup completed. Keep your recovery backup safe.'),
        findsOneWidget,
      );
      await t.tap(find.text('Account 0').first);
      await t.pumpAndSettle();
      expect(app.section, AppSection.settings);
      app.selectSection(AppSection.home);
      await t.pumpAndSettle();
      expect(intro, findsNothing);
      app.completePublicSetupEvent();
      await t.pumpAndSettle();
      expect(
        intro,
        findsNothing,
        reason: 'Adding another wallet is not the first app introduction.',
      );
    },
  );
  testWidgets('attention defers the introduction and focus cannot reach Home', (
    t,
  ) async {
    t.view.physicalSize = const Size(393, 852);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final signer = VaultController(CustodyObservationNative());
    final app = _IntroductionApp(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      networkService: RemovalNetworkService(),
      accountDisplayNameStore: EditorStore(),
      accountAvatarStore: MemoryAvatarStore(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    final semantics = t.ensureSemantics();
    try {
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await t.pumpAndSettle();
      app.completePublicSetupEvent();
      app.recoveryMessage = AppMessage.phraseScreenshotExposure;
      app.notifyListeners();
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('home-introduction-dismiss')),
        findsNothing,
      );
      expect(find.text('Recovery words may be exposed'), findsOneWidget);
      app.recoveryMessage = null;
      app.notifyListeners();
      await t.pumpAndSettle();
      final intro = find.byKey(const ValueKey('home-introduction-dismiss'));
      expect(intro, findsOneWidget);
      expect(t.getSemantics(intro).getSemanticsData().label, 'Close');
      for (var i = 0; i < 8; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
        final focus = FocusManager.instance.primaryFocus?.context;
        if (focus != null) {
          expect(focus.findAncestorWidgetOfExactType<HomeActionTile>(), isNull);
          expect(focus.findAncestorWidgetOfExactType<HomeDialButton>(), isNull);
        }
      }
      expect(
        SystemChrome.latestStyle?.statusBarIconBrightness,
        Brightness.light,
      );
      t.semantics.tap(
        find.semantics.byPredicate(
          (node) =>
              node.label == 'Close' &&
              node.getSemanticsData().hasAction(SemanticsAction.tap),
        ),
      );
      await t.pumpAndSettle();
      expect(intro, findsNothing);
      expect(app.stage, AppStage.shell);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('completion pulse changes the bar without repeating completion', (
    t,
  ) async {
    var completions = 0;
    Widget subject(double stroke) => MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: SharedScanPresentation(
        camera: const ColoredBox(color: Colors.grey),
        message: 'Receiving request',
        progress: 1,
        progressStrokeWidth: stroke,
        onProgressComplete: () => completions++,
        onCancel: () async {},
      ),
    );
    for (final (stroke, height) in [(5.0, 6.0), (7.0, 8.0), (5.0, 6.0)]) {
      await t.pumpWidget(subject(stroke));
      await t.pump(const Duration(milliseconds: 121));
      await t.pump();
      expect(t.getSize(find.byType(ScanProgressBar)).height, height);
      expect(completions, 1);
      expect(t.takeException(), isNull);
    }
  });
  testWidgets('the live Home behind Scan exposes no semantics or tap', (
    t,
  ) async {
    var homeTaps = 0;
    final semantics = t.ensureSemantics();

    await t.pumpWidget(
      MaterialApp(
        home: ScanCardBackdrop(
          builder: (_) => TextButton(
            onPressed: () => homeTaps++,
            child: const Text('Background Home action'),
          ),
          child: SharedScanPresentation(
            camera: const ColoredBox(color: Colors.grey),
            message: 'Existing scan status',
            onCancel: () async {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('Background Home action'), findsNothing);
    await t.tapAt(const Offset(4, 300));
    expect(homeTaps, 0);
    semantics.dispose();
  });
  testWidgets('draft Welcome keeps create and restore destinations', (
    tester,
  ) async {
    var creates = 0, restores = 0;
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: WelcomeScreen(
          onCreate: () => creates++,
          onRestore: () => restores++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Vault in your hands'), findsOneWidget);
    expect(find.text('Your Zcash, under seal.'), findsNothing);
    final create = find.byKey(const ValueKey('welcome-create'));
    final restore = find.byKey(const ValueKey('welcome-restore'));
    expect(tester.getSize(create), const Size(240, 50));
    expect(tester.getRect(restore).top - tester.getRect(create).bottom, 16);
    await tester.tap(find.text('New Vault'));
    await tester.tap(find.text('Import Vault'));
    expect((creates, restores), (1, 1));
  });
  testWidgets('notice is below the dark Home card and before both tiles', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: HomePresentation(
            header: const Text('Account 0'),
            network: const HomeNetworkChip(label: 'Zcash Mainnet'),
            connect: HomeActionTile(
              label: 'Connect wallet',
              icon: VaultGlyph.link,
              identifier: 'connect',
              onTap: () {},
            ),
            receive: HomeActionTile(
              label: 'Check address',
              icon: VaultGlyph.shieldCheck,
              identifier: 'receive',
              onTap: () {},
            ),
            scan: HomeDialButton(
              label: 'Scan Request',
              identifier: 'scan',
              onTap: () {},
            ),
            guidance: HomeGuidanceCard(
              kind: 'exposure',
              icon: VaultGlyph.info,
              message: 'Existing safety notice',
              actions: [
                TextButton(
                  onPressed: () {},
                  child: const Text('Existing recovery action'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = tester.getRect(find.byKey(const ValueKey('home-vault-card')));
    expect(
      tester.getRect(find.text('Existing safety notice')).top,
      greaterThan(card.bottom),
    );
    expect(
      tester.getRect(find.text('Existing recovery action')).bottom,
      lessThan(tester.getRect(find.byKey(const ValueKey('connect'))).top),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('scan close is inside the card and keeps its existing action', (
    tester,
  ) async {
    var closes = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedScanPresentation(
          camera: const ColoredBox(color: Colors.grey),
          message: 'Existing scan status',
          onCancel: () async {
            closes++;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = find.byKey(const ValueKey('scan-modal-card'));
    expect(card, findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.byTooltip('Cancel scan')),
      findsOneWidget,
    );
    expect(find.byType(AppBar), findsNothing);
    await tester.tap(find.byTooltip('Cancel scan'));
    expect(closes, 1);
  });
}
