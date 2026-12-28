import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';
import 'package:vizor_vault/features/setup/screens/setup_backup_screens.dart';

import 'support/design_capture.dart';
import 'support/word_display_actor.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final cancelledBeforeDelivery in [false, true]) {
    testWidgets(
      'word preparation retains public introduction and retired paint contains only masks; cancelled=$cancelledBeforeDelivery',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final semantics = tester.ensureSemantics();
        final surfaceKey = GlobalKey();
        final native = WordDisplayActor()
          ..heldConsume = Completer<WordDisplayReply>();
        final words = WordDisplayController(
          native,
          WordDisplayRequest.setup('b' * 64, 1, 3),
          cancelNative: native.cancel,
          isCurrent: () => true,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: WordDisplayScreen(
              surfaceKey: surfaceKey,
              controller: words,
              onClose: () => unawaited(words.close()),
              onContinue: () {},
              preparing: SetupBackupIntroductionScreen(
                surfaceKey: surfaceKey,
                onShowWords: null,
                onBack: null,
              ),
            ),
          ),
        );
        var ended = false;
        final running = words.run();
        unawaited(running.then((_) => ended = true));
        addTearDown(() async {
          words.dispose();
          native.delivered?.dispose();
          await native.dispose();
        });
        await tester.pumpAndSettle();
        expect(find.byType(SetupBackupIntroductionScreen), findsOneWidget);
        expect(find.bySemanticsLabel('Word 1'), findsNothing);
        expect(words.hasPublished, isFalse);
        final owner = native.delivered!;
        final page = tester.element(find.byType(StepScaffold));
        final card = find.byKey(const ValueKey('setup-backup-card'));
        final beforeCard = tester.getRect(card);
        final beforeTitle = tester.getRect(find.text('Your recovery words'));
        final beforeNotice = tester.getRect(
          find.text(
            'Vizor Vault can never show these words again after setup.',
          ),
        );
        final scroll = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        scroll.jumpTo(scroll.maxScrollExtent / 2);
        await tester.pump();
        final beforeOffset = scroll.pixels;
        if (cancelledBeforeDelivery) {
          await words.close();
          native.heldConsume!.complete(owner);
          for (var i = 0; i < 4; i++) {
            await tester.pump();
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
          expect(ended, isTrue);
          expect(owner.disposed, isTrue);
          expect(words.hasPublished, isFalse);
          expect(find.bySemanticsLabel('Word 1'), findsNothing);
          expect(native.reads, hasLength(1));
          semantics.dispose();
          return;
        }
        native.heldConsume!.complete(owner);
        await tester.pumpAndSettle();
        expect(find.byType(SetupBackupIntroductionScreen), findsNothing);
        expect(find.bySemanticsLabel('Word 1'), findsOneWidget);
        expect(words.hasPublished, isTrue);
        expect(tester.element(find.byType(StepScaffold)), same(page));
        final revealedScroll = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(revealedScroll.pixels, beforeOffset);
        revealedScroll.jumpTo(0);
        await tester.pump();
        expect(tester.getRect(card), beforeCard);
        expect(tester.getRect(find.text('Your recovery words')), beforeTitle);
        expect(
          tester.getRect(
            find.text(
              'Vizor Vault can never show these words again after setup.',
            ),
          ),
          beforeNotice,
        );

        const hinge = Rect.fromLTWH(420, 0, 24, 800);
        addTearDown(tester.view.reset);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(864, 800)
          ..displayFeatures = const [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        await tester.pumpAndSettle();
        final foldedCard = tester.getRect(card);
        final action = find.widgetWithText(VaultButton, 'I wrote them down');
        expect(foldedCard.right, lessThanOrEqualTo(hinge.left));
        expect(tester.getRect(action).right, lessThanOrEqualTo(hinge.left));
        expect(action.hitTestable(), findsOneWidget);
        expect(find.byType(VaultTaskFrame), findsOneWidget);
        expect(tester.element(find.byType(StepScaffold)), same(page));
        words.beginContinuation();
        expect(owner.disposed, isTrue);
        await tester.pumpAndSettle();
        expect(find.byType(SetupBackupIntroductionScreen), findsNothing);
        expect(find.bySemanticsLabel('Word 1'), findsNothing);
        expect(find.text('Your recovery words'), findsOneWidget);
        expect(find.text('******'), findsNWidgets(24));
        expect(tester.getRect(card), foldedCard);
        expect(tester.widget<VaultButton>(action).onPressed, isNull);
        expect(find.byType(EditableText), findsNothing);
        expect(native.reads, hasLength(1));
        native.end(WordDisplayEnd.continued);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
        expect(ended, isTrue);
        expect(tester.takeException(), isNull);
        semantics.dispose();
      },
    );
  }
  for (final size in [
    const Size(375, 812),
    const Size(320, 640),
    const Size(768, 1024),
    const Size(1024, 768),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
        testWidgets(
          'public non-mnemonic W fixture reflows at $size x$scale ${platform.name}',
          (tester) async {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            final semantics = tester.ensureSemantics();
            final native = WordDisplayActor();
            final words = WordDisplayController(
              native,
              WordDisplayRequest.setup('a' * 64, 2, 3),
              cancelNative: native.cancel,
              isCurrent: () => true,
            );
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light)
                    .copyWith(platform: platform),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: WordDisplayScreen(
                  controller: words,
                  onClose: () => unawaited(words.close()),
                  onContinue: () => unawaited(words.close()),
                ),
              ),
            );
            var ended = false;
            final running = words.run();
            unawaited(running.then((_) => ended = true));
            addTearDown(() async {
              words.dispose();
              await native.dispose();
            });
            await tester.pumpAndSettle();
            final owner = words.words!;
            expect(find.byType(EditableText), findsNothing);
            expect(find.byType(SelectableText), findsNothing);
            expect(tester.testTextInput.hasAnyClients, isFalse);
            final labels = <String>[];
            void visit(SemanticsNode node) {
              labels.add(node.getSemanticsData().label);
              node.visitChildren((child) {
                visit(child);
                return true;
              });
            }

            visit(
              tester
                  .binding
                  .renderViews
                  .single
                  .owner!
                  .semanticsOwner!
                  .rootSemanticsNode!,
            );
            expect(labels.any((label) => label.contains('fixture')), isFalse);
            expect(
              find.bySemanticsLabel(
                'Accessibility reads word positions only, never the words.',
              ),
              findsOneWidget,
            );
            for (var position = 1; position <= 24; position++) {
              expect(find.bySemanticsLabel('Word $position'), findsOneWidget);
            }
            if (size == const Size(375, 812) && scale == 1) {
              expect(
                tester
                    .state<ScrollableState>(find.byType(Scrollable).first)
                    .position
                    .maxScrollExtent,
                0,
              );
            }
            final done = find.widgetWithText(VaultButton, 'I wrote them down');
            expect(tester.getRect(done).bottom, lessThanOrEqualTo(size.height));
            await tester.tap(done);
            expect(owner.disposed, isTrue);
            await tester.pumpAndSettle();
            for (var i = 0; i < 4; i++) {
              await tester.pump();
              await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            }
            expect(ended, isTrue);
            expect(find.text('fixture'), findsNothing);
            expect(find.bySemanticsLabel('Word 1'), findsNothing);
            expect(tester.takeException(), isNull);

            semantics.dispose();
          },
        );
      }
    }
  }
}
