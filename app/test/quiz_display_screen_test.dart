import 'dart:ui' show Tristate, CheckedState;
import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';
import 'package:vizor_vault/features/recovery/state/quiz_display_controller.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';

import 'support/design_capture.dart';
import 'support/credential_operation_actor.dart';
import 'support/material_symbols_test_font.dart';
import 'support/quiz_display_actor.dart';

Finder quizHeading(int round) => find.byWidgetPredicate(
  (widget) =>
      widget is Semantics && widget.properties.label == 'Select word $round',
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });
  for (final lifecycle in [false, true]) {
    testWidgets(
      'late quiz feedback stays silent while covered; lifecycle=$lifecycle',
      (tester) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final announcements = <String>[];
        binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
          SystemChannels.accessibility,
          (event) async {
            if (event is Map && event['type'] == 'announce') {
              announcements.add((event['data'] as Map)['message'] as String);
            }
            return null;
          },
        );
        final credentials = CredentialOperationActor();
        final privacy = PrivacyCoverController(credentials, clearInput: () {});
        const cover = PrivacyCover(1, 1, PrivacyState.empty);
        credentials.covers.add(cover);
        await privacy.acknowledgeFrame(cover);
        final pending = Completer<QuizDisplayReply>();
        final native = QuizDisplayActor()..heldAnswer = pending;
        final quiz = QuizDisplayController(
          client: native,
          initial: quizFrame(),
          isCurrent: () => true,
          cancelNative: native.cancel,
          onFailure: (_) async => fail('valid synthetic fixture'),
          onComplete: (_) {},
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          quiz.dispose();
          privacy.dispose();
          await native.dispose();
          await credentials.dispose();
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
            SystemChannels.accessibility,
            null,
          );
        });
        await quiz.run();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: AppPrivacyScope(
              privacy: privacy,
              child: QuizDisplayScreen(controller: quiz),
            ),
          ),
        );
        final choosing = quiz.choose(1);
        await tester.pump();
        privacy.setForeground(false);
        if (lifecycle) {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        }
        pending.complete(const QuizAnswered(QuizFeedback.wrong, 2));
        await choosing;
        await tester.pump();
        expect(announcements, isEmpty);
      },
    );
  }
  testWidgets(
    'pending retry retains the five options and the spent public tries count',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final native = QuizDisplayActor()..feedback = QuizFeedback.wrong;
      final quiz = QuizDisplayController(
        client: native,
        initial: quizFrame(),
        isCurrent: () => true,
        cancelNative: native.cancel,
        onFailure: (_) async => fail('valid fixture'),
        onComplete: (_) {},
      );
      addTearDown(() async {
        quiz.dispose();
        await native.dispose();
      });
      await quiz.run();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: QuizDisplayScreen(controller: quiz),
        ),
      );
      await tester.pumpAndSettle();
      final rows = find.byWidgetPredicate(
        (w) => w is AnimatedContainer && w.constraints?.minHeight == 58,
      );
      final original = [for (var i = 0; i < 5; i++) tester.getRect(rows.at(i))];
      final first = quiz.choices!;
      native.heldAdvance = Completer<QuizDisplayReply>();
      await quiz.choose(1);
      await tester.pump();
      final counter = find.byKey(const ValueKey('vault.quizDisplay.tries'));
      String? tries() => tester.widget<Semantics>(counter).properties.label;
      expect(tries(), '2 wrong picks left');
      await tester.pump(const Duration(milliseconds: 520));
      expect(first.disposed, isFalse);
      expect(quiz.choices, same(first));
      expect(tries(), '2 wrong picks left');
      expect([
        for (var i = 0; i < 5; i++) tester.getRect(rows.at(i)),
      ], original);
      for (final word in quizCanaries) {
        expect(find.text(word), findsOneWidget);
      }
      final next = publicQuizChoices(quizFrame(revision: 11, tries: 2));
      native.heldAdvance!.complete(next);
      await tester.pump();
      expect(first.disposed, isTrue);
      expect(tries(), '2 wrong picks left');
      expect([
        for (var i = 0; i < 5; i++) tester.getRect(rows.at(i)),
      ], original);
      expect(
        find.ancestor(
          of: find.text(quizCanaries.first),
          matching: find.byType(AnimatedSwitcher),
        ),
        findsNothing,
      );
      await tester.pumpAndSettle();
      await quiz.close();
      expect(next.choices.disposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('public heading keeps its geometry from round 9 to 10', (
    tester,
  ) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final native = QuizDisplayActor();
    final quiz = QuizDisplayController(
      client: native,
      initial: quizFrame(round: 9),
      isCurrent: () => true,
      cancelNative: native.cancel,
      onFailure: (_) async => fail('valid fixture'),
      onComplete: (_) {},
    );
    addTearDown(() async {
      quiz.dispose();
      await native.dispose();
    });
    await quiz.run();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: QuizDisplayScreen(controller: quiz),
      ),
    );
    await tester.pumpAndSettle();
    final before = tester.getRect(quizHeading(9));
    await quiz.choose(1);
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();
    expect(tester.getRect(quizHeading(10)), before);
    await quiz.close();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reduced motion publishes fresh choices without a word fade delay',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final native = QuizDisplayActor();
      final quiz = QuizDisplayController(
        client: native,
        initial: quizFrame(),
        isCurrent: () => true,
        cancelNative: native.cancel,
        onFailure: (_) async => fail('valid fixture'),
        onComplete: (_) {},
      );
      addTearDown(() async {
        quiz.dispose();
        await native.dispose();
      });
      await quiz.run();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: QuizDisplayScreen(controller: quiz),
        ),
      );
      await tester.pumpAndSettle();
      native.heldAdvance = Completer<QuizDisplayReply>();
      await quiz.choose(1);
      await tester.pump(const Duration(milliseconds: 260));
      final next = publicQuizChoices(quizFrame(revision: 11, round: 2));
      native.heldAdvance!.complete(next);
      await tester.pump();
      final word = find.text(quizCanaries.first);
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: word, matching: find.byType(FadeTransition)).first,
      );
      expect(fade.opacity.value, 1);
      expect(quizHeading(2), findsOneWidget);
      await quiz.close();
      expect(next.choices.disposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'retirement during a held press clears choices without answering',
    (tester) async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final native = QuizDisplayActor();
      final quiz = QuizDisplayController(
        client: native,
        initial: quizFrame(),
        isCurrent: () => true,
        cancelNative: native.cancel,
        onFailure: (_) async => fail('valid fixture'),
        onComplete: (_) {},
      );
      addTearDown(() async {
        quiz.dispose();
        await native.dispose();
      });
      await quiz.run();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: QuizDisplayScreen(controller: quiz),
        ),
      );
      await tester.pumpAndSettle();
      final owner = quiz.choices!;
      final press = await tester.startGesture(
        tester.getCenter(
          find.bySemanticsIdentifier('vault.quizDisplay.option.1'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));
      quiz.retire();
      await tester.pumpWidget(const SizedBox());
      await press.cancel();
      await tester.pump();
      expect(owner.disposed, isTrue);
      expect(native.answers, 0);
      expect(tester.takeException(), isNull);
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      for (final cancelLate in [false, true]) {
        testWidgets(
          'Q masked preparation ${platform.name} ${brightness.name} cancel=$cancelLate',
          (tester) async {
            binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
            final view = (
              name: '${platform.name}-375-${brightness.name}',
              size: const Size(375, 812),
              textScale: 1.0,
              brightness: brightness,
            );
            configureCaptureViewport(tester, view, safeArea: true);
            final native = QuizDisplayActor()
              ..heldAdvance = Completer<QuizDisplayReply>();
            var published = 0;
            final quiz = QuizDisplayController(
              client: native,
              initial: quizFrame(),
              isCurrent: () => true,
              cancelNative: native.cancel,
              onFailure: (_) async => fail('valid held fixture'),
              onComplete: (_) {},
              onPublished: () => published++,
            );
            addTearDown(() async {
              quiz.dispose();
              await native.dispose();
            });
            final boundary = GlobalKey();
            await tester.pumpWidget(
              MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness, platform: platform),
                home: RepaintBoundary(
                  key: boundary,
                  child: QuizDisplayScreen(
                    controller: quiz,
                    preparing: WordDisplayScreen.concealed(
                      onClose: () => unawaited(quiz.close()),
                      onContinue: () {},
                    ),
                  ),
                ),
              ),
            );
            final running = quiz.run();
            await tester.pumpAndSettle();
            expect(find.text('Your secret passphrase'), findsOneWidget);
            expect(
              find.bySemanticsIdentifier('vault.quizDisplay.option.1'),
              findsNothing,
            );
            expect(
              find.bySemanticsIdentifier('vault.wordDisplay.position.1'),
              findsNothing,
            );
            expect(published, 0);
            if (!cancelLate) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'quiz-first-payload-masked-words',
                viewport: view,
                primaryControls: const [],
                evidence: const {
                  'scope': 'Constant masks only; no recovery words or choices in this capture',
                },
              );
            }
            final first = publicQuizChoices(quizFrame());
            native.heldAdvance!.complete(first);
            await running;
            await tester.pumpAndSettle();
            expect(published, 1);
            expect(quizHeading(1), findsOneWidget);
            native.heldAdvance = Completer<QuizDisplayReply>();
            await quiz.choose(1);
            await tester.pump(const Duration(milliseconds: 300));
            await tester.pump();
            expect(first.choices.disposed, isTrue);
            expect(quiz.choices, isNull);
            expect(quizHeading(1), findsOneWidget);
            for (final canary in quizCanaries) {
              expect(find.text(canary), findsNothing);
            }
            for (var i = 1; i <= 5; i++) {
              expect(
                find.bySemanticsIdentifier('vault.quizDisplay.option.$i'),
                findsNothing,
              );
            }
            expect(
              find.bySemanticsIdentifier('vault.quizDisplay.pending'),
              findsOneWidget,
            );
            if (!cancelLate) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'quiz-next-payload-masked-choices',
                viewport: view,
                primaryControls: const [],
                evidence: const {
                  'scope': 'Constant masks only; previous choice owner already disposed',
                },
              );
            }
            if (cancelLate) await quiz.close();
            final next = publicQuizChoices(quizFrame(revision: 11, round: 2));
            native.heldAdvance!.complete(next);
            await tester.pumpAndSettle();
            expect(published, cancelLate ? 1 : 2);
            expect(next.choices.disposed, cancelLate);
            expect(quizHeading(2), cancelLate ? findsNothing : findsOneWidget);
            expect(native.advances, 2);
            expect(native.answers, 1);
            await quiz.close();
            expect(next.choices.disposed, isTrue);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final size in [
      const Size(320, 640),
      const Size(375, 812),
      const Size(768, 1024),
      const Size(1024, 768),
    ]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('Q public fixture ${platform.name} $size x$scale', (
          tester,
        ) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final semantics = tester.ensureSemantics();
          final native = QuizDisplayActor();
          final quiz = QuizDisplayController(
            client: native,
            initial: quizFrame(),
            isCurrent: () => true,
            cancelNative: native.cancel,
            onFailure: (_) async => fail('valid fixture'),
            onComplete: (_) {},
          );
          await quiz.run();
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light)
                  .copyWith(platform: platform),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: RepaintBoundary(
                key: boundary,
                child: QuizDisplayScreen(controller: quiz),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                  .isNotEmpty &&
              ((size.width == 375 && scale == 1) ||
                  (size.width == 320 && scale == 2))) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'quiz-${platform.name}',
              viewport: (
                name: '${size.width.toInt()}-x$scale',
                size: size,
                textScale: scale,
                brightness: Brightness.light,
              ),
              primaryControls: ['vault.quizDisplay.option.1'],
              evidence: {
                'source': 'public synthetic canaries; host render only',
              },
            );
          }
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.ready'),
            findsOneWidget,
          );
          expect(quizHeading(1), findsOneWidget);
          expect(find.byType(EditableText), findsNothing);
          expect(find.byType(SelectableText), findsNothing);
          for (var i = 0; i < 5; i++) {
            final option = find.bySemanticsIdentifier(
              'vault.quizDisplay.option.${i + 1}',
            );
            final data = tester.getSemantics(option).getSemanticsData();
            expect(
              data.label,
              platform == TargetPlatform.iOS
                  ? quizCanaries[i]
                  : 'Option ${i + 1}',
            );
            expect(data.value, isEmpty);
            expect(data.hint, isEmpty);
            expect(data.tooltip, isEmpty);
            expect(data.flagsCollection.isEnabled, Tristate.none);
            expect(data.flagsCollection.isSelected, Tristate.none);
            expect(data.flagsCollection.isChecked, CheckedState.none);
            expect(data.hasAction(SemanticsAction.tap), isTrue);
          }
          expect(tester.takeException(), isNull);
          final owner = quiz.choices!;
          quiz.retire();
          await tester.pump();
          expect(owner.disposed, isTrue);
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.option.1'),
            findsNothing,
          );
          for (final canary in quizCanaries) {
            expect(find.text(canary), findsNothing);
          }
          await tester.pumpWidget(const SizedBox());
          quiz.dispose();
          await native.dispose();
          semantics.dispose();
        });
      }
    }
    for (final feedback in QuizFeedback.values) {
      testWidgets(
        'Q ${platform.name} ${feedback.name} feedback preserves only permitted option content and AX state',
        (tester) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          final semantics = tester.ensureSemantics();
          final native = QuizDisplayActor()..feedback = feedback;
          final quiz = QuizDisplayController(
            client: native,
            initial: quizFrame(),
            isCurrent: () => true,
            cancelNative: native.cancel,
            onFailure: (_) async => fail('valid feedback'),
            onComplete: (_) {},
          );
          await quiz.run();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light)
                  .copyWith(platform: platform),
              home: QuizDisplayScreen(controller: quiz),
            ),
          );
          await tester.pumpAndSettle();
          final option = find.bySemanticsIdentifier(
            'vault.quizDisplay.option.1',
          );
          final before = tester.getSemantics(option).getSemanticsData();
          await tester.tap(option);
          await tester.pump();
          await quiz.choose(1);
          await tester.pump();
          expect(native.answers, 1);
          if (feedback == QuizFeedback.wrong) {
            expect(quizHeading(1), findsOneWidget);
            expect(
              find.byKey(const ValueKey("vault.quizDisplay.tries")),
              findsOneWidget,
            );
            expect(
              tester
                  .getSemantics(
                    find.byKey(const ValueKey("vault.quizDisplay.tries")),
                  )
                  .label,
              "2 wrong picks left",
            );
            for (var i = 0; i < 5; i++) {
              expect(find.text(quizCanaries[i]), findsOneWidget);
              expect(
                find.bySemanticsIdentifier("vault.quizDisplay.option.${i + 1}"),
                findsOneWidget,
              );
            }
            final after = tester.getSemantics(option).getSemanticsData();
            expect(after.flagsCollection.isEnabled, Tristate.isFalse);
            expect(after.flagsCollection.isButton, isFalse);
            expect(after.hasAction(SemanticsAction.tap), isFalse);
          } else {
            final after = tester.getSemantics(option).getSemanticsData();
            expect(after.label, before.label);
            expect(after.value, before.value);
            expect(after.hint, before.hint);
            expect(after.tooltip, before.tooltip);
            expect(after.flagsCollection, before.flagsCollection);
            expect(after.actions, before.actions);
          }
          expect(quiz.answer?.feedback, feedback);
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.feedback'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsIdentifier('vault.quizDisplay.ready'),
            findsNothing,
          );
          await quiz.close();
          await tester.pump();
          await tester.pumpWidget(const SizedBox());
          quiz.dispose();
          await native.dispose();
          semantics.dispose();
        },
      );
    }
  }
}
