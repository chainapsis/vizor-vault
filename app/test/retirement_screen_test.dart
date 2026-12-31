import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/metal_knob.dart';
import 'package:vizor_vault/core/design/widgets/liquid_metal.dart';

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/retirement_diagnostic.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/wallet/screens/retirement_screen.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart'
    show ReviewApprovalDock;
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';

// Exercise the pending UI without starting a removal or credential operation.
class _GuideController extends AppController {
  _GuideController(super.signer, RecordingRetirementService service)
    : super(
        passphraseService: PassphraseFake(),
        retirementService: service,
        networkService: RemovalNetworkService(),
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
      );

  bool _pending = false;
  @override
  bool get retirementBusy => _pending;

  void showPending(bool value) {
    _pending = value;
    notifyListeners();
  }
}

class _OutcomeController extends _GuideController {
  _OutcomeController(super.signer, super.service, this.retry);

  final bool retry;
  int checks = 0;
  @override
  bool get canCheckRetirement =>
      stage == AppStage.retirement && retry && !retirementBusy;
  @override
  RetirementDiagnostic? get retirementDiagnostic => stage == AppStage.retirement
      ? RetirementDiagnostic.tryParse({
          'version': 1,
          'phase': 'retirement-final-inventory',
        })
      : null;
  @override
  Future<void> checkRetirementAgain() async {
    checks++;
    showPending(true);
  }
}

void main() {
  setUpAll(() async {
    final geist = FontLoader('Geist')
      ..addFont(rootBundle.load('assets/fonts/Geist-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-Bold.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Geist-SemiBold.ttf'));
    await geist.load();
  });
  for (final retry in [true, false]) {
    testWidgets(
      'split removal result keeps actions and support together retry=$retry',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(864, 800)
          ..displayFeatures = const [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(420, 0, 24, 800),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        addTearDown(tester.view.reset);
        final signer = VaultController(CustodyObservationNative());
        final service = RecordingRetirementService();
        final app = _OutcomeController(signer, service, retry);
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        app.selectSection(AppSection.settings);
        app.openRetirement();
        app.retirementMessage = retry
            ? AppMessage.removalUnconfirmed
            : AppMessage.removalCleanupUncertain;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: app),
          ),
        );
        await tester.pumpAndSettle();
        final title = find.text(
          retry
              ? ScreenCopy.checkWalletRemoval
              : ScreenCopy.removalNeedsAttention,
        );
        final check = vaultControl(VaultSemanticIds.retirementRecheck);
        final close = vaultControl(VaultSemanticIds.actionClose);
        final support = vaultControl(VaultSemanticIds.reviewSupportDetails);
        expect(check, retry ? findsOneWidget : findsNothing);
        expect(find.byType(VaultTaskFrame), findsOneWidget);
        for (final target in [title, support, if (retry) check, close]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        final viewport = tester.getRect(
          find
              .ancestor(
                of: support,
                matching: find.byType(SingleChildScrollView),
              )
              .first,
        );
        final badge = find.byType(ResultBadge);
        final group = tester
            .getRect(badge)
            .expandToInclude(tester.getRect(support));
        // Match the plain result's 24 pt top inset and 36 pt footer.
        final center = (viewport.top + 24 + viewport.bottom - 36) / 2;
        expect(group.center.dy, closeTo(center, 1));
        final button = retry ? check : close;
        final actionRect = tester.getRect(button);
        final phase = find.text(
          ScreenCopy.removalPhase('retirement-final-inventory'),
        );
        expect(phase, findsNothing);
        await tester.tap(support);
        await tester.pumpAndSettle();
        expect(phase, findsOneWidget);
        expect(tester.getRect(button), actionRect);
        await tester.tap(support);
        await tester.pumpAndSettle();
        expect(phase, findsNothing);
        expect(title, findsOneWidget);
        expect(tester.getRect(badge).top, closeTo(group.top, 1));
        if (retry) {
          final before = tester.getRect(check);
          await tester.tap(check);
          await tester.pumpAndSettle();
          expect(tester.getRect(check), before);
          for (final action in [check, close, support]) {
            expect(action.hitTestable(), findsNothing);
            await tester.tapAt(tester.getCenter(action));
          }
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(app.stage, AppStage.retirement);
          expect(app.checks, 1);
          expect(phase, findsNothing);
          app.showPending(false);
          await tester.pumpAndSettle();
          await tester.tap(close);
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.shell);
        expect(app.section, AppSection.settings);
        expect(service.launches, isEmpty);
        expect(service.cancellations, isEmpty);
      },
    );
  }

  testWidgets('split removal warning scrolls and Keep returns to Settings', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(864, 520)
      ..displayFeatures = const [
        ui.DisplayFeature(
          bounds: Rect.fromLTWH(420, 0, 24, 520),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
    addTearDown(tester.view.reset);
    final signer = VaultController(CustodyObservationNative());
    final service = RecordingRetirementService();
    final app = _GuideController(signer, service);
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    final entry = vaultControl(VaultSemanticIds.retirementEntry);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(app.stage, AppStage.retirement);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    final keep = vaultControl(VaultSemanticIds.retirementKeep);
    final dock = find.byType(ReviewApprovalDock);
    final card = find.byType(GroupCard);
    final name = app.accountDisplayName.customLabel ?? app.homeWalletName;
    for (final target in [
      keep,
      find.text(ScreenCopy.removeThisWallet),
      find.text(ScreenCopy.removeWalletDescription(name)),
      card,
      dock,
    ]) {
      final rect = tester.getRect(target);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(420));
    }
    expect(card.hitTestable(), findsNothing);
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    expect(card.hitTestable(), findsOneWidget);
    expect(keep.hitTestable(), findsOneWidget);
    expect(
      find.bySemanticsLabel('Slide to remove').hitTestable(),
      findsOneWidget,
    );
    app.showPending(true);
    await tester.pump();
    expect(tester.widget<ReviewApprovalDock>(dock).enabled, isFalse);
    expect(keep.hitTestable(), findsNothing);
    await tester.tapAt(tester.getCenter(keep));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(app.stage, AppStage.retirement);
    app.showPending(false);
    await tester.pumpAndSettle();
    await tester.tap(keep);
    await tester.pumpAndSettle();
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(service.launches, isEmpty);
    expect(service.cancellations, isEmpty);
  });

  testWidgets(
    'removal guidance shares the account text column and page gutters',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 812);
      addTearDown(tester.view.reset);
      final signer = VaultController(CustodyObservationNative());
      final app = _GuideController(signer, RecordingRetirementService());
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.openRetirement();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RetirementScreen(
            controller: app,
            accountName: AccountDisplayName.fromLocalInput('Main'),
            showRecoveryGuidance: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = tester.getRect(find.byType(GroupCard));
      final track = tester.getRect(
        find.byKey(const ValueKey('slide-to-approve-control')),
      );
      expect(card.left, track.left);
      expect(card.right, track.right);
      final start = tester.getTopLeft(find.text('Main')).dx;
      for (final text in [
        ScreenCopy.confirmRecoveryWordsFirst,
        ScreenCopy.exposedWordsMoveFunds,
      ]) {
        expect(tester.getTopLeft(find.text(text)).dx, start);
      }
    },
  );

  testWidgets('retirement keeps a fitting figure-space display name together', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 840);
    addTearDown(tester.view.reset);
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      vaultService: vault,
      networkService: RemovalNetworkService(),
      passphraseService: PassphraseFake(sessions: vault.sessions),
      accountService: RecordingAccountService(),
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    app.openRetirement();
    expect(app.stage, AppStage.retirement);
    const alias = 'WWWWWWWWW\u2007WWWWWWWWWW';
    final name = AccountDisplayName.fromLocalInput(alias);
    expect(name.customLabel, alias);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.noScaling),
          child: child!,
        ),
        home: RetirementScreen(controller: app, accountName: name),
      ),
    );
    await tester.pumpAndSettle();
    final description = ScreenCopy.removeWalletDescription(alias);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.text(description),
        matching: find.byType(RichText),
      ),
    );
    final start = paragraph.text.toPlainText().indexOf(alias);
    expect(start, greaterThanOrEqualTo(0));
    final selection = TextSelection(
      baseOffset: start,
      extentOffset: start + alias.length,
    );
    final painter = TextPainter(
      text: paragraph.text,
      textDirection: paragraph.textDirection,
      textScaler: paragraph.textScaler,
    )..layout(maxWidth: 312);
    try {
      expect(painter.getBoxesForSelection(selection), hasLength(1));
    } finally {
      painter.dispose();
    }
    expect(
      paragraph.getBoxesForSelection(selection),
      hasLength(1),
      reason: 'Balancing must keep the fitting U+2007 name on one line',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final safeBottom in [0.0, 24.0, 48.0]) {
      testWidgets(
        'undocked removal clears navigation $platform safe=$safeBottom',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = const Size(320, 400);
          t.view.padding = FakeViewPadding(top: 24, bottom: safeBottom);
          t.view.viewPadding = FakeViewPadding(top: 24, bottom: safeBottom);
          t.platformDispatcher.textScaleFactorTestValue = 2;
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(state: VaultState.unavailable),
            passphraseService: PassphraseFake(),
          );
          addTearDown(() {
            app.dispose();
            signer.dispose();
            t.view.reset();
            t.platformDispatcher.clearTextScaleFactorTestValue();
          });
          await app.refreshInventory();
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: RetirementScreen(
                controller: app,
                accountName: AccountDisplayName.defaultAccount0,
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(find.byType(ReviewApprovalDock), findsNothing);
          final scroll = t.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          expect(scroll.position.maxScrollExtent, greaterThan(0));
          scroll.position.jumpTo(scroll.position.maxScrollExtent);
          await t.pump();
          final viewport = t.getRect(find.byType(SingleChildScrollView));
          final content = t.getRect(
            find.byKey(const ValueKey('retirement-decision-content')),
          );
          final expected =
              platform == TargetPlatform.android && safeBottom == 48
              ? 64.0
              : 40.0;
          expect(viewport.bottom - content.bottom, expected);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
  for (final brightness in Brightness.values) {
    testWidgets(
      'danger removal mark keeps the fixed slide fill in ${brightness.name}',
      (t) async {
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: PassphraseFake(),
          retirementService: RecordingRetirementService(),
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        app.openRetirement();
        expect(app.stage, AppStage.retirement);
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: RetirementScreen(
              controller: app,
              accountName: AccountDisplayName.defaultAccount0,
            ),
          ),
        );
        await t.pumpAndSettle();
        final badge = find.byType(ResultBadge);
        final title = find.text(ScreenCopy.removeThisWallet);
        final detail = find.text(
          ScreenCopy.removeWalletDescription(app.homeWalletName),
        );
        final card = find.byType(GroupCard);
        expect(t.getTopLeft(title).dy - t.getBottomLeft(badge).dy, 24);
        expect(t.getTopLeft(detail).dy - t.getBottomLeft(title).dy, 10);
        expect(t.getTopLeft(card).dy - t.getBottomLeft(detail).dy, 28);
        final frame = t.getRect(find.byType(Scaffold));
        expect(frame.width, 680);
        expect(
          frame.center.dx,
          t.view.physicalSize.width / t.view.devicePixelRatio / 2,
        );
        expect(t.getTopLeft(card).dx, frame.left + 24);
        expect(t.getBottomRight(card).dx, frame.right - 24);
        final shape =
            t
                    .widget<DecoratedBox>(
                      find
                          .descendant(
                            of: card,
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as ShapeDecoration;
        expect(
          (shape.shape as RoundedSuperellipseBorder).borderRadius,
          BorderRadius.circular(24),
        );
        expect(
          shape.shadows?.length ?? 0,
          brightness == Brightness.light ? 4 : 0,
        );
        expect(find.text(app.homeWalletName), findsOneWidget);
        expect(
          t.widget<AccountAvatarImage>(find.byType(AccountAvatarImage)).avatar,
          app.accountAvatar,
        );
        expect(t.widget<ResultBadge>(badge).tone, ResultTone.danger);
        final scroll = t.getRect(find.byType(SingleChildScrollView));
        final contentCenterY =
            (t.getTopLeft(badge).dy + t.getBottomLeft(card).dy) / 2;
        expect(
          contentCenterY,
          closeTo((scroll.top + 16 + scroll.bottom - 40) / 2, 1),
        );
        final mark = find.descendant(
          of: badge,
          matching: find.byIcon(VaultIcons.close),
        );
        expect(t.widget<Icon>(mark).color, t.element(badge).colors.danger);
        final track = find.byKey(const ValueKey('slide-to-approve-control'));
        final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
        final colors = t.element(track).colors;
        expect(
          (t.widget<DecoratedBox>(track).decoration as BoxDecoration).color,
          Color.alphaBlend(colors.dangerWash, colors.surfaceSunken),
        );
        expect(t.widget<MetalKnob>(knob).destructive, isTrue);
        final ring = find.descendant(
          of: knob,
          matching: find.byType(LiquidMetal),
        );
        expect(
          t.widget<LiquidMetal>(ring).image,
          const AssetImage(MetalKnob.ringTexture),
        );
        expect(find.text('Remove this vault?'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final brightness in Brightness.values) {
    for (final compact in [false, true]) {
      testWidgets(
        'retirement native handoff in ${brightness.name}, compact=$compact',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = compact
              ? const Size(320, 720)
              : const Size(390, 844);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            PlatformCapabilityClient.channel,
            (call) async {
              if (call.method == 'recommendedToastTimeout') {
                return {'version': 1, 'milliseconds': 4000};
              }
              throw MissingPluginException();
            },
          );
          addTearDown(() {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              PlatformCapabilityClient.channel,
              null,
            );
          });
          final signer = VaultController(CustodyObservationNative());
          final service = RecordingRetirementService();
          final app = AppController(
            signer,
            passphraseService: PassphraseFake(),
            retirementService: service,
            networkService: RemovalNetworkService(),
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
          );
          addTearDown(() {
            app.dispose();
            signer.dispose();
          });
          await app.refreshInventory();
          app.selectSection(AppSection.settings);
          final boundary = GlobalKey();
          final semantics = tester.ensureSemantics();
          try {
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(brightness)
                      .copyWith(platform: TargetPlatform.iOS),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(compact ? 2 : 1)),
                    child: child!,
                  ),
                  home: ProductShell(controller: app),
                ),
              ),
            );
            await tester.pumpAndSettle();
            await tester.scrollUntilVisible(
              find.text('Remove this vault'),
              200,
              scrollable: find.descendant(
                of: find.byType(SettingsScreen),
                matching: find.byType(Scrollable),
              ),
            );
            await tester.ensureVisible(
              vaultControl(VaultSemanticIds.retirementEntry),
            );
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.retirementEntry));
            await tester.pumpAndSettle();
            expect(find.text('Remove this vault?'), findsOneWidget);
            expect(find.bySemanticsLabel('Keep vault'), findsOneWidget);
            final dock = find.byKey(
              const ValueKey('retirement-primary-action-dock'),
            );
            expect(
              tester.getRect(dock).bottom,
              lessThanOrEqualTo(compact ? 720 : 844),
            );
            expect(
              find.bySemanticsLabel('Slide to remove').hitTestable(),
              findsOneWidget,
            );
            expect(service.launches, isEmpty);
            expect(service.cancellations, isEmpty);
            await tester.tap(
              vaultControl(VaultSemanticIds.retirementKeep).hitTestable(),
            );
            await tester.pumpAndSettle();
            expect(app.stage, AppStage.shell);
            expect(app.section, AppSection.settings);
            expect(service.launches, isEmpty);
            expect(service.cancellations, isEmpty);
            app.openRetirement();
            await tester.pumpAndSettle();
            expect(find.text('Remove this vault?'), findsOneWidget);
            expect(tester.takeException(), isNull);
            if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
              final rendered =
                  boundary.currentContext!.findRenderObject()
                      as RenderRepaintBoundary;
              await tester.runAsync(() async {
                final image = await rendered.toImage();
                final bytes = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                image.dispose();
                const directory = String.fromEnvironment(
                  'VAULT_CAPTURE_DIRECTORY',
                  defaultValue: '../artifacts/flutter-retirement',
                );
                final output = File(
                  '$directory/retirement-${brightness.name}-${compact ? 'narrow-large-text' : 'phone'}.png',
                );
                await output.parent.create(recursive: true);
                await output.writeAsBytes(bytes!.buffer.asUint8List());
              });
            }
            final receipt = Completer<RetirementStatus>();
            final confirmationElement = tester.element(
              find.byKey(const ValueKey('retirement-decision-content')),
            );
            final dockBounds = tester.getRect(dock);
            service.onLaunch = (_) => receipt.future;
            tester.semantics.tap(
              vaultSemanticsControl(VaultSemanticIds.retirementApprove),
            );
            await tester.pump();
            expect(service.launches, hasLength(1));
            expect(app.retirementBusy, isTrue);
            expect(find.bySemanticsLabel('Removing vault…'), findsOneWidget);
            expect(find.text('Remove this vault?'), findsOneWidget);
            expect(
              tester.element(
                find.byKey(const ValueKey('retirement-decision-content')),
              ),
              same(confirmationElement),
            );
            expect(tester.getRect(dock), dockBounds);
            expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
            expect(
              vaultControlAncestor<VaultButton>(
                VaultSemanticIds.actionPageClose,
              ),
              findsNothing,
            );
            expect(find.text('Close'), findsNothing);
            await tester.binding.handlePopRoute();
            await tester.pump();
            await tester.dragFrom(const Offset(10, 300), const Offset(180, 0));
            await tester.pump(const Duration(milliseconds: 300));
            expect(app.stage, AppStage.retirement);
            expect(app.retirementBusy, isTrue);
            expect(service.cancellations, isEmpty);
            receipt.complete(RetirementStatus.cancelled);
            await tester.pumpAndSettle();
            await tester.pump(const Duration(milliseconds: 351));
            await tester.pump();
            expect(app.retirementMessage, AppMessage.removalCancelled);
            expect(find.byType(VaultShortStatusLayout), findsNothing);
            final toast = find.bySemanticsIdentifier(VaultSemanticIds.toast);
            expect(toast, findsNothing);
            expect(find.text('Removal cancelled'), findsNothing);
            expect(
              find.text('Your vault remains on this phone.'),
              findsNothing,
            );
            expect(find.text('Remove this vault?'), findsOneWidget);
            expect(app.canLaunchRetirement, isTrue);
            expect(app.retirementBusy, isFalse);
            expect(
              find.bySemanticsLabel('Slide to remove').hitTestable(),
              findsOneWidget,
            );
            expect(
              vaultControl(VaultSemanticIds.retirementKeep).hitTestable(),
              findsOneWidget,
            );
            expect(
              tester.getRect(dock).bottom,
              lessThanOrEqualTo(compact ? 720 : 844),
            );
            expect(toast, findsNothing);
            await app.refreshInventory();
            await tester.pumpAndSettle();
            expect(toast, findsNothing);
            expect(service.launches, hasLength(1));
            expect(app.custodyFault, isNull);
            expect(app.inventory!.state, VaultState.locked);
            await tester.dragFrom(const Offset(10, 300), const Offset(180, 0));
            await tester.pumpAndSettle();
            expect(app.stage, AppStage.shell);
            expect(service.cancellations, isEmpty);
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }
}
