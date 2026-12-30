import 'dart:ui' as ui;

import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/widgets/ascii_field.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:flutter/rendering.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/vault_semantic_finders.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);

  for (final empty in [true, false]) {
    for (final reduced in [false, true]) {
      testWidgets(
        'Android launch to ${empty ? 'Welcome' : 'Home'} reduced=$reduced',
        (t) async {
          final rig = RetirementRig();
          if (empty) rig.empty();
          addTearDown(() async {
            await t.pumpWidget(const SizedBox.shrink());
            await rig.dispose();
          });
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.dark),
              home: MediaQuery(
                data: MediaQueryData.fromView(t.view)
                    .copyWith(disableAnimations: reduced),
                child: ProductShell(controller: rig.app),
              ),
            ),
          );
          final mark = find.image(
            const AssetImage('assets/marks/vault-lock.webp'),
          );
          expect(mark, findsOneWidget);
          final start = t.getRect(mark);
          await rig.app.refreshInventory();
          await t.pump();
          expect(rig.app.stage, empty ? AppStage.welcome : AppStage.shell);
          expect(
            empty ? find.byType(WelcomeScreen) : find.byType(HomeScreen),
            findsOneWidget,
          );
          if (empty) {
            expect(
              t.widget<VaultLogoMetal>(find.byType(VaultLogoMetal)).fadeIn,
              isFalse,
            );
          }
          if (!reduced) {
            expect(t.getRect(mark), start);
            await t.pump(const Duration(milliseconds: 110));
            final fade = find.ancestor(
              of: mark,
              matching: find.byType(FadeTransition),
            );
            expect(
              t.widget<FadeTransition>(fade.first).opacity.value,
              closeTo(.5, .02),
            );
            await t.pump(const Duration(milliseconds: 110));
          }
          expect(mark, findsNothing);
          await t.pumpAndSettle();
          if (empty) {
            await t.tap(find.byKey(const ValueKey('welcome-create')));
            await t.pumpAndSettle();
            await rig.app.goBack();
            await t.pump();
            expect(find.byType(WelcomeScreen), findsOneWidget);
            expect(mark, findsNothing);
            expect(
              t.widget<VaultLogoMetal>(find.byType(VaultLogoMetal)).fadeIn,
              isTrue,
            );
            await t.pumpAndSettle();
          }
        },
      );
    }
  }

  for (final addition in [false, true]) {
    testWidgets(
      'split Welcome after ${addition ? 'Add wallet' : 'setup interruption'}',
      (t) async {
        configureCaptureViewport(t, (
          name: 'fold',
          size: const Size(864, 800),
          textScale: 1.5,
          brightness: Brightness.light,
        ));
        t.view.displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
        addTearDown(t.view.resetDisplayFeatures);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        if (!addition) {
          rig.empty();
          rig.vault.setupInterrupted = true;
        }
        await rig.app.refreshInventory();
        if (addition) {
          rig.app.selectSection(AppSection.settings);
          await rig.app.addWallet();
        }
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(controller: rig.app),
          ),
        );
        await t.pumpAndSettle();
        if (addition) {
          await t.tap(vaultControl(VaultSemanticIds.setupHowContinue));
          await t.pumpAndSettle();
        }
        for (final target in [
          if (addition) ...[
            find.byType(VaultLogoMetal),
            vaultControl(VaultSemanticIds.actionBack),
            find.text('Vizor Vault'),
          ] else
            find.text('Setup needs attention'),
          vaultControl(VaultSemanticIds.setupCreate),
          vaultControl(VaultSemanticIds.setupRestore),
        ]) {
          await t.ensureVisible(target);
          await t.pumpAndSettle();
          final rect = t.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        expect(
          vaultControl(VaultSemanticIds.setupRestore).hitTestable(),
          findsOneWidget,
        );
        if (addition) {
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(rig.app.stage, AppStage.shell);
          expect(rig.app.section, AppSection.settings);
        } else {
          expect(rig.vault.setupInterruptionAcknowledgements, 1);
          await t.tap(vaultControl(VaultSemanticIds.setupRestore));
          await t.pumpAndSettle();
          expect(rig.app.setupIntroductionPending, isTrue);
          await t.binding.handlePopRoute();
          await t.pumpAndSettle();
          expect(rig.app.stage, AppStage.welcome);
          expect(rig.vault.setupInterruptionAcknowledgements, 1);
        }
        expect(rig.recovery.calls, isEmpty);
      },
    );
  }

  testWidgets('Welcome keeps both setup routes on one side of a hinge', (
    t,
  ) async {
    configureCaptureViewport(t, (
      name: 'fold',
      size: const Size(864, 800),
      textScale: 1.0,
      brightness: Brightness.light,
    ));
    const hinge = Rect.fromLTWH(420, 0, 24, 800);
    t.view.displayFeatures = const [
      ui.DisplayFeature(
        bounds: hinge,
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
    ];
    addTearDown(t.view.resetDisplayFeatures);
    final rig = RetirementRig()..empty();
    addTearDown(() async {
      await t.pumpWidget(const SizedBox.shrink());
      await rig.dispose();
    });
    await rig.app.refreshInventory();
    await t.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await t.pumpAndSettle();

    final create = find.byKey(const ValueKey('welcome-create'));
    final restore = find.byKey(const ValueKey('welcome-restore'));
    for (final target in [
      create,
      restore,
      find.byType(AsciiField),
      find.byType(VaultLogoMetal),
      find.text('Vizor Vault'),
      find.text('Offline transaction signer for Vizor Wallet'),
    ]) {
      expect(t.getRect(target).right, lessThanOrEqualTo(hinge.left));
    }
    expect(t.getRect(create).bottom, lessThan(t.getRect(restore).top));
    for (final (button, mode) in [
      (create, RecoveryMode.create),
      (restore, RecoveryMode.restore),
    ]) {
      expect(button.hitTestable(), findsOneWidget);
      await t.tap(button);
      await t.pumpAndSettle();
      expect(rig.app.setupIntroductionPending, isTrue);
      expect(rig.app.setupMode, mode);
      expect(rig.recovery.calls, isEmpty);
      await rig.app.goBack();
      await t.pumpAndSettle();
      expect(find.byType(WelcomeScreen), findsOneWidget);
    }
  });

  for (final viewport in [
    ...captureViewports,
    (
      name: '320-568-200-light',
      size: const Size(320, 568),
      textScale: 2.0,
      brightness: Brightness.light,
    ),
  ]) {
    for (final withBack in [false, true]) {
      testWidgets(
        'Welcome entry and addition actions at ${viewport.name} back=$withBack',
        (t) async {
          configureCaptureViewport(t, viewport, safeArea: true);
          final semantics = t.ensureSemantics();
          try {
            final actions = <String>[];
            await t.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(viewport.brightness),
                home: WelcomeScreen(
                  onCreate: () => actions.add('create'),
                  onRestore: () => actions.add('restore'),
                  onBack: withBack ? () => actions.add('back') : null,
                ),
              ),
            );
            await t.pumpAndSettle();
            expect(
              t.getTopLeft(find.byType(SingleChildScrollView)).dy,
              t.view.padding.top / t.view.devicePixelRatio,
              reason: 'Scrolling content stays below the status bar.',
            );
            expect(
              find.bySemanticsIdentifier(VaultSemanticIds.screenWelcome),
              findsOneWidget,
            );
            expect(find.text('Vizor Vault'), findsOneWidget);
            expect(find.bySemanticsLabel('Vizor Vault'), findsOneWidget);
            final mark = find.byType(VaultLogoMetal);
            final subtitle = find.text(
              'Offline transaction signer for Vizor Wallet',
            );
            expect(mark, findsOneWidget);
            expect(subtitle, findsOneWidget);
            final artworkFrame = !withBack
                ? find.ancestor(of: mark, matching: find.byType(FittedBox))
                : mark;
            if (t.getSize(artworkFrame).height > 0) {
              expect(
                t.getRect(mark).bottom,
                lessThanOrEqualTo(t.getRect(find.text('Vizor Vault')).top),
              );
            } else {
              // The illustration yields all its room to large text; the
              // words/actions remain scrollable at their full text size.
              expect(t.getSize(artworkFrame), Size.zero);
            }
            expect(
              t.getRect(subtitle).bottom,
              lessThan(
                t.getRect(find.byKey(const ValueKey('welcome-create'))).top,
              ),
            );
            expect(
              find.bySemanticsIdentifier(VaultSemanticIds.settingsEntry),
              findsNothing,
            );
            final create = find.byKey(const ValueKey('welcome-create'));
            final restore = find.byKey(const ValueKey('welcome-restore'));
            final heading = t.widget<Text>(find.text('Vizor Vault'));
            expect(heading.style!.fontWeight, FontWeight.w500);
            expect(heading.style!.fontSize, greaterThanOrEqualTo(36));
            expect(
              t.getSemantics(find.text('Vizor Vault')).flagsCollection.isHeader,
              isTrue,
            );
            expect(
              t.getRect(create).center.dx,
              closeTo(viewport.size.width / 2, .01),
            );
            expect(
              t.getRect(restore).center.dx,
              closeTo(viewport.size.width / 2, .01),
            );
            if (!withBack &&
                viewport.textScale == 1 &&
                viewport.size.height >= 812) {
              expect(create.hitTestable(), findsOneWidget);
              expect(restore.hitTestable(), findsOneWidget);
              expect(
                t.getRect(create).top,
                greaterThan(viewport.size.height * .65),
              );
              expect(
                t.getRect(restore).bottom,
                lessThanOrEqualTo(viewport.size.height - 34),
              );
            }
            for (final (button, label, event, id) in [
              (
                create,
                'Set up new vault',
                'create',
                VaultSemanticIds.setupCreate,
              ),
              (
                restore,
                'Restore from secret passphrase',
                'restore',
                VaultSemanticIds.setupRestore,
              ),
            ]) {
              await t.ensureVisible(button);
              await t.pumpAndSettle();
              expect(button.hitTestable(), findsOneWidget);
              expect(t.getSize(button).height, greaterThanOrEqualTo(54));
              final text = find.descendant(
                of: button,
                matching: find.text(label),
              );
              expect(
                t.getRect(text).center.dx,
                closeTo(t.getRect(button).center.dx, .01),
              );
              expect(
                t.getRect(text).bottom,
                lessThanOrEqualTo(t.getRect(button).bottom),
              );
              final paragraph = t.renderObject<RenderParagraph>(text);
              expect(t.widget<Text>(text).textAlign, TextAlign.center);
              expect(paragraph.didExceedMaxLines, isFalse);
              expect(
                t.getRect(text).top,
                greaterThan(t.getRect(button).top + 8),
              );
              expect(
                paragraph.textScaler.scale(paragraph.text.style!.fontSize!),
                (t.widget<Text>(text).style!.fontSize!) * viewport.textScale,
              );
              final control = find.bySemanticsIdentifier(id);
              expect(control, findsOneWidget);
              expect(
                t
                    .getSemantics(control)
                    .getSemanticsData()
                    .hasAction(SemanticsAction.tap),
                isTrue,
              );
              expect(t.getSemantics(control).getSemanticsData().label, label);
              t.semantics.tap(vaultSemanticsControl(id));
              await t.pump();
              expect(actions.last, event);
              await t.tap(text);
              expect(actions.last, event);
            }
            expect(actions, ['create', 'create', 'restore', 'restore']);
            expect(t.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }
  for (final viewport in [
    ...captureViewports,
    (
      name: '320-100-light',
      size: const Size(320, 740),
      textScale: 1.0,
      brightness: Brightness.light,
    ),
  ]) {
    for (final message in [
      AppMessage.setupInterrupted,
      AppMessage.recoveryInterrupted,
      AppMessage.recoveryScreenshotDiscarded,
      AppMessage.recoveryScreenshotExposure,
    ]) {
      testWidgets('Welcome outcome $message at ${viewport.name}', (t) async {
        configureCaptureViewport(t, viewport, safeArea: true);
        final semantics = t.ensureSemantics();
        try {
          final events = <String>[];
          final exposure = message == AppMessage.recoveryScreenshotExposure;
          final boundary = GlobalKey();
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(viewport.brightness),
              debugShowCheckedModeBanner: false,
              home: RepaintBoundary(
                key: boundary,
                child: WelcomeScreen(
                  notice: AppCopy.message(message),
                  onCreate: () => events.add('create'),
                  onRestore: () => events.add('restore'),
                  onReviewExposure: exposure
                      ? () => events.add('exposure')
                      : null,
                ),
              ),
            ),
          );
          await t.pumpAndSettle();
          expect(find.byType(ResultScaffold), findsOneWidget);
          expect(find.byType(VaultLogoMetal), findsNothing);
          expect(find.text('Setup needs attention'), findsOneWidget);
          expect(find.text(AppCopy.message(message)), findsOneWidget);
          var messageNode = t.getSemantics(find.text(AppCopy.message(message)));
          while (!messageNode.flagsCollection.isLiveRegion &&
              messageNode.parent != null) {
            messageNode = messageNode.parent!;
          }
          expect(messageNode.flagsCollection.isLiveRegion, isTrue);
          expect(
            find.bySemanticsIdentifier(VaultSemanticIds.screenWelcome),
            findsOneWidget,
          );
          final guide = find.widgetWithText(
            VaultListRow,
            'Secret passphrase may be exposed',
          );
          expect(guide, exposure ? findsOneWidget : findsNothing);
          expect(find.text('Nothing was signed.'), findsNothing);
          await captureDesignSurface(
            t,
            boundaryKey: boundary,
            scenario: 'welcome-${message.name}',
            viewport: viewport,
            primaryControls: const [
              'Set up new vault',
              'Restore from secret passphrase',
            ],
          );
          final scrollables = find.byType(Scrollable);
          if (scrollables.evaluate().isNotEmpty) {
            final scroll = t.state<ScrollableState>(scrollables.first);
            if (scroll.position.maxScrollExtent > 0) {
              scroll.position.jumpTo(scroll.position.maxScrollExtent);
              await t.pumpAndSettle();
              await captureDesignSurface(
                t,
                boundaryKey: boundary,
                scenario: 'welcome-${message.name}-bottom',
                viewport: viewport,
                primaryControls: const [
                  'Set up new vault',
                  'Restore from secret passphrase',
                ],
              );
            }
          }
          if (exposure) {
            await t.ensureVisible(guide);
            await t.pumpAndSettle();
            expect(
              t
                  .getSemantics(find.text('Secret passphrase may be exposed'))
                  .getSemanticsData()
                  .hasAction(SemanticsAction.tap),
              isTrue,
            );
            await t.tap(guide);
            expect(events, ['exposure']);
          }
          for (final (id, event) in [
            (VaultSemanticIds.setupCreate, 'create'),
            (VaultSemanticIds.setupRestore, 'restore'),
          ]) {
            final control = vaultControl(id);
            await t.ensureVisible(control);
            await t.pumpAndSettle();
            expect(control.hitTestable(), findsOneWidget);
            await t.tap(control);
            expect(events.last, event);
          }
          expect(t.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }
  }
  testWidgets(
    'Welcome outcome keeps disabled setup callbacks and supplied Back',
    (t) async {
      var backs = 0;
      final semantics = t.ensureSemantics();
      try {
        await t.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: WelcomeScreen(
              notice: AppCopy.message(AppMessage.recoveryInterrupted),
              onCreate: null,
              onRestore: null,
              onBack: () => backs++,
            ),
          ),
        );
        await t.pumpAndSettle();
        for (final id in [
          VaultSemanticIds.setupCreate,
          VaultSemanticIds.setupRestore,
        ]) {
          final control = vaultControl(id);
          expect(
            t
                .getSemantics(control)
                .getSemanticsData()
                .hasAction(SemanticsAction.tap),
            isFalse,
          );
        }
        await t.tap(vaultControl(VaultSemanticIds.actionBack));
        expect(backs, 1);
        expect(t.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
  testWidgets('Welcome hides Testnet chrome for a fixture and keeps Back', (
    t,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var network = 2;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.keplr.vizor.vault/native'),
      (_) async => {
        'version': 1,
        'network': network,
        'epoch': signerNetworkState.epoch + 1,
      },
    );
    await verifyNativeSignerNetwork();
    addTearDown(() async {
      network = 1;
      await verifyNativeSignerNetwork();
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.keplr.vizor.vault/native'),
        null,
      );
    });
    var backs = 0;
    await t.pumpWidget(
      MaterialApp(
        home: WelcomeScreen(
          onCreate: () {},
          onRestore: () {},
          onBack: () => backs++,
        ),
      ),
    );
    expect(kSignerNetwork, 'testnet');
    expect(find.text('Zcash testnet'), findsNothing);
    expect(find.bySemanticsLabel('Zcash testnet'), findsNothing);
    await t.tap(vaultControl(VaultSemanticIds.actionBack));
    expect(backs, 1);
  });
}
