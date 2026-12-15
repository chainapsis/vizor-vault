import 'dart:async';
import 'dart:ui'
    show DisplayFeature, DisplayFeatureState, DisplayFeatureType, Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/motion/shaker.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';
import 'package:vizor_vault/features/recovery/state/quiz_display_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'support/design_capture.dart';
import 'support/material_symbols_test_font.dart';
import 'support/quiz_display_actor.dart';

List<String> displayedWords(QuizDisplayController quiz) => [
  for (var i = 0; i < 5; i++) quiz.choices!.word(i),
];

QuizChoices reorderedChoices(SetupFlowSnapshot frame) {
  final shift = (frame.revision! - 10) % 5;
  final words = [...quizCanaries.skip(shift), ...quizCanaries.take(shift)];
  return QuizDisplayReply.parse(
    {
      ...QuizDisplayRequest(frame).fields,
      'phase': 'quizReady',
      'triesLeft': frame.triesLeft,
      'status': 'choices',
      'choices': <Object?>[...words],
    },
    QuizDisplayRequest(frame).fields,
    QuizReplyKind.advance,
  ) as QuizChoices;
}

/// The native contract reissues the same five words in a new order on retry.
class ReshufflingQuizActor extends QuizDisplayActor {
  @override
  Future<QuizDisplayReply> advanceQuiz(QuizDisplayRequest request) async {
    final reply = await super.advanceQuiz(request);
    if (reply is! QuizChoices) return reply;
    reply.choices.dispose();
    return lastChoices = reorderedChoices(reply.frame);
  }
}

class QuizRig {
  QuizRig({void Function(SetupFlowSnapshot)? onComplete}) {
    quiz = QuizDisplayController(
      client: native,
      initial: quizFrame(),
      isCurrent: () => true,
      cancelNative: native.cancel,
      onFailure: (_) async => fail('valid public quiz fixture'),
      onComplete: onComplete ?? (_) {},
    );
  }
  final native = ReshufflingQuizActor()..feedback = QuizFeedback.wrong;
  late final QuizDisplayController quiz;

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    quiz.dispose();
    final held = native.heldAdvance;
    if (held != null && !held.isCompleted) {
      held.complete(reorderedChoices(quizFrame(revision: 11, tries: 2)));
      await tester.pump();
    }
    await native.dispose();
  }
}

Finder option(int slot) =>
    find.bySemanticsIdentifier('vault.quizDisplay.option.$slot');

Future<void> mountQuiz(
  WidgetTester tester,
  QuizRig rig,
  TargetPlatform platform,
) async {
  await rig.quiz.run();
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light, platform: platform),
      home: QuizDisplayScreen(controller: rig.quiz),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  setUpAll(() async {
    await loadCaptureFonts();
    await loadMaterialSymbolsTestFont();
  });

  testWidgets('folding keeps quiz controls together through a retry and Back', (
    tester,
  ) async {
    final rig = QuizRig();
    addTearDown(() => rig.dispose(tester));
    await mountQuiz(tester, rig, TargetPlatform.android);
    final first = rig.quiz.choices!;
    const hinge = Rect.fromLTWH(420, 0, 24, 800);
    addTearDown(tester.view.reset);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(864, 800)
      ..displayFeatures = const [
        DisplayFeature(
          bounds: hinge,
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ];
    await tester.pumpAndSettle();
    expect(rig.quiz.choices, same(first));
    final back = find.bySemanticsIdentifier(VaultSemanticIds.actionBack);
    final tries = find.byKey(const ValueKey('vault.quizDisplay.tries'));
    for (final target in [
      back,
      find.byKey(const ValueKey('vault.quizDisplay.heading')),
      for (var slot = 1; slot <= 5; slot++) option(slot),
      tries,
    ]) {
      expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
    }
    await tester.tap(option(1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 520));
    await tester.pumpAndSettle();
    expect(first.disposed, isTrue);
    expect(
      tester.widget<Semantics>(tries).properties.label,
      '2 wrong picks left',
    );
    expect(rig.quiz.isWrongPick(5), isTrue);
    expect(tester.getRect(option(5)).right, lessThanOrEqualTo(hinge.left));
    final retry = rig.quiz.choices!;
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(retry.disposed, isTrue);
    expect(option(1), findsNothing);
    expect(rig.native.answers, 1);
    expect(rig.native.cancellations, 1);
  });

  testWidgets('wrong pick retains the current five options through feedback', (
    tester,
  ) async {
    final rig = QuizRig();
    addTearDown(() => rig.dispose(tester));
    await rig.quiz.run();
    final owner = rig.quiz.choices!;
    expect(displayedWords(rig.quiz), quizCanaries);
    await rig.quiz.choose(1);
    expect(rig.quiz.answer?.triesLeft, 2);
    expect(rig.quiz.choices, same(owner));
    expect(owner.disposed, isFalse);
    expect(displayedWords(rig.quiz), quizCanaries);
  });

  testWidgets('a retried wrong word cannot spend another native attempt', (
    tester,
  ) async {
    final rig = QuizRig();
    addTearDown(() => rig.dispose(tester));
    await rig.quiz.run();
    final initial = displayedWords(rig.quiz);
    await rig.quiz.choose(1);
    await tester.pump(const Duration(milliseconds: 520));
    expect(displayedWords(rig.quiz).toSet(), initial.toSet());
    expect(displayedWords(rig.quiz), isNot(initial));
    expect(displayedWords(rig.quiz).last, initial.first);
    expect(rig.quiz.canChoose, isTrue);
    expect(rig.native.answers, 1);
    await rig.quiz.choose(5);
    expect(rig.native.answers, 1, reason: 'the same wrong word is unavailable');
    expect(rig.quiz.isWrongPick(5), isTrue);
    await rig.quiz.choose(1);
    expect(
      rig.native.answers,
      2,
      reason: 'an untried word is still selectable',
    );
  });

  testWidgets('two wrong words stay marked by identity after reshuffling', (
    tester,
  ) async {
    final rig = QuizRig();
    addTearDown(() => rig.dispose(tester));
    await rig.quiz.run();
    await rig.quiz.choose(1);
    await tester.pump(const Duration(milliseconds: 520));
    await rig.quiz.choose(1);
    await tester.pump(const Duration(milliseconds: 520));
    expect(displayedWords(rig.quiz).toSet(), quizCanaries.toSet());
    expect(rig.quiz.isWrongPick(4), isTrue);
    expect(rig.quiz.isWrongPick(5), isTrue);
    expect(rig.quiz.isWrongPick(1), isFalse);
    await rig.quiz.choose(4);
    await rig.quiz.choose(5);
    expect(rig.native.answers, 2);
  });

  testWidgets('position advance clears a primed wrong-word set', (
    tester,
  ) async {
    final rig = QuizRig();
    addTearDown(() => rig.dispose(tester));
    await rig.quiz.run();
    await rig.quiz.choose(1);
    await tester.pump(const Duration(milliseconds: 520));
    expect(
      rig.quiz.hasWrongPicks,
      isTrue,
      reason: 'positive retention control',
    );
    rig.native.feedback = QuizFeedback.correct;
    await rig.quiz.choose(1);
    await tester.pump(const Duration(milliseconds: 260));
    expect(rig.quiz.frame.round, 2);
    expect(rig.quiz.hasWrongPicks, isFalse);
    for (var slot = 1; slot <= 5; slot++) {
      expect(rig.quiz.isWrongPick(slot), isFalse);
    }
    await rig.quiz.choose(4);
    expect(
      rig.native.answers,
      3,
      reason: 'a prior wrong word is available again',
    );
  });

  testWidgets('three wrong picks clear state before a fresh quiz restarts', (
    tester,
  ) async {
    SetupFlowSnapshot? completed;
    final rig = QuizRig(onComplete: (frame) => completed = frame);
    addTearDown(() => rig.dispose(tester));
    await rig.quiz.run();
    for (var attempt = 1; attempt <= 3; attempt++) {
      await rig.quiz.choose(1);
      expect(rig.quiz.hasWrongPicks, isTrue, reason: 'prime before clearing');
      expect(rig.quiz.choices, isNotNull);
      await tester.pump(const Duration(milliseconds: 520));
    }
    expect(completed?.phase, SetupFlowPhase.backupExhausted);
    expect(rig.native.answers, 3);
    expect(rig.quiz.hasWrongPicks, isFalse);
    final restarted = QuizRig();
    addTearDown(() => restarted.dispose(tester));
    await restarted.quiz.run();
    expect(restarted.quiz.frame.triesLeft, 3);
    expect(restarted.quiz.hasWrongPicks, isFalse);
    await restarted.quiz.choose(1);
    expect(restarted.native.answers, 1);
    expect(restarted.quiz.hasWrongPicks, isTrue);
  });

  testWidgets('dispose clears primed wrong picks and their choice owner', (
    tester,
  ) async {
    final rig = QuizRig();
    addTearDown(() => rig.dispose(tester));
    await rig.quiz.run();
    final owner = rig.quiz.choices!;
    await rig.quiz.choose(1);
    expect(rig.quiz.hasWrongPicks, isTrue, reason: 'prime before disposal');
    rig.quiz.dispose();
    expect(rig.quiz.hasWrongPicks, isFalse);
    expect(rig.quiz.choices, isNull);
    expect(owner.disposed, isTrue);
  });

  testWidgets('cover clears primed wrong picks while a retry read is pending', (
    tester,
  ) async {
    final rig = QuizRig();
    addTearDown(() => rig.dispose(tester));
    await rig.quiz.run();
    rig.native.heldAdvance = Completer<QuizDisplayReply>();
    await rig.quiz.choose(1);
    await tester.pump(const Duration(milliseconds: 520));
    expect(rig.quiz.hasWrongPicks, isTrue, reason: 'prime before concealment');
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(rig.quiz.hasWrongPicks, isFalse);
    expect(rig.quiz.choices, isNull);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('${platform.name} wrong feedback never blanks the five rows', (
      tester,
    ) async {
      final rig = QuizRig();
      addTearDown(() => rig.dispose(tester));
      await mountQuiz(tester, rig, platform);
      for (final word in quizCanaries) {
        expect(find.text(word), findsOneWidget, reason: 'live content control');
      }
      rig.native.heldAdvance = Completer<QuizDisplayReply>();
      await rig.quiz.choose(1);
      for (var frame = 0; frame < 55; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        for (final word in quizCanaries) {
          final text = find.text(word);
          expect(text, findsOneWidget, reason: 'feedback frame $frame');
          final fade = find.ancestor(
            of: text,
            matching: find.byType(FadeTransition),
          );
          expect(
            tester.widget<FadeTransition>(fade.first).opacity.value,
            1,
            reason: 'content is painted, not merely retained in the tree',
          );
        }
      }
      expect(rig.native.advances, 2, reason: 'the pending retry was exercised');
      rig.native.heldAdvance!.complete(
        reorderedChoices(quizFrame(revision: 11, tries: 2)),
      );
      await tester.pump();
      for (final word in quizCanaries) {
        final text = find.text(word);
        expect(text, findsOneWidget);
        final fade = find.ancestor(
          of: text,
          matching: find.byType(FadeTransition),
        );
        expect(tester.widget<FadeTransition>(fade.first).opacity.value, 1);
      }
      expect(displayedWords(rig.quiz).toSet(), quizCanaries.toSet());
      expect(displayedWords(rig.quiz).last, quizCanaries.first);
    });

    testWidgets('${platform.name} wrong word is grey without a red fill or X', (
      tester,
    ) async {
      final rig = QuizRig();
      addTearDown(() => rig.dispose(tester));
      await mountQuiz(tester, rig, platform);
      expect(
        tester.widget<Text>(find.text('fixture')).style?.color,
        VaultColors.light.ink,
      );
      await rig.quiz.choose(1);
      await tester.pump();
      expect(
        find.text('fixture'),
        findsOneWidget,
        reason: 'retained word control',
      );
      expect(
        tester.widget<Text>(find.text('fixture')).style?.color,
        VaultColors.light.inkSecondary,
      );
      final box = tester.widget<AnimatedContainer>(
        find.descendant(
          of: option(1),
          matching: find.byType(AnimatedContainer),
        ),
      );
      final decoration = box.decoration! as BoxDecoration;
      expect(decoration.color, VaultColors.light.surfaceSunken);
      expect(decoration.color, isNot(VaultColors.light.dangerSoft));
      expect(
        (decoration.border! as Border).top.color,
        isNot(VaultColors.light.danger),
      );
      expect(
        find.descendant(of: option(1), matching: find.byIcon(VaultIcons.close)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: option(1),
          matching: find.byIcon(VaultIcons.chevronRight),
        ),
        findsOneWidget,
        reason: 'the normal trailing glyph remains',
      );
      expect(
        tester.widget<Text>(find.text('sample')).style?.color,
        VaultColors.light.ink,
      );
    });

    testWidgets(
      '${platform.name} wrong option is unavailable without an action',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final rig = QuizRig();
        addTearDown(() async {
          await rig.dispose(tester);
        });
        try {
          await mountQuiz(tester, rig, platform);
          final before = tester.getSemantics(option(1)).getSemanticsData();
          expect(before.flagsCollection.isButton, isTrue);
          expect(before.hasAction(SemanticsAction.tap), isTrue);
          await rig.quiz.choose(1);
          await tester.pump(const Duration(milliseconds: 520));
          await tester.pump();
          expect(
            option(5),
            findsOneWidget,
            reason: 'the reshuffled word is present',
          );
          final unavailable = tester.getSemantics(option(5)).getSemanticsData();
          expect(
            unavailable.label,
            platform == TargetPlatform.iOS
                ? 'fixture, unavailable'
                : 'Option 5, unavailable',
          );
          expect(unavailable.flagsCollection.isEnabled, Tristate.isFalse);
          expect(unavailable.flagsCollection.isButton, isFalse);
          expect(unavailable.flagsCollection.isFocused, Tristate.none);
          expect(unavailable.hasAction(SemanticsAction.tap), isFalse);
          expect(
            tester
                .widget<GestureDetector>(
                  find.descendant(
                    of: option(5),
                    matching: find.byType(GestureDetector),
                  ),
                )
                .onTap,
            isNull,
          );
          expect(
            tester
                .widget<FocusableActionDetector>(
                  find.descendant(
                    of: option(5),
                    matching: find.byType(FocusableActionDetector),
                  ),
                )
                .enabled,
            isFalse,
          );
          await tester.tap(option(5), warnIfMissed: false);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          expect(rig.native.answers, 1);
          final available = tester.getSemantics(option(1)).getSemanticsData();
          expect(available.hasAction(SemanticsAction.tap), isTrue);
          expect(available.flagsCollection.isButton, isTrue);
          await tester.tap(option(1));
          expect(rig.native.answers, 2);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets('${platform.name} wrong pick retains shake haptic and tries', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      final calls = <MethodCall>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          calls.add(call);
          return null;
        },
      );
      final rig = QuizRig();
      addTearDown(() async {
        await rig.dispose(tester);
        debugDefaultTargetPlatformOverride = null;
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });
      await mountQuiz(tester, rig, platform);
      final trigger = tester.widget<Shaker>(find.byType(Shaker)).trigger;
      await rig.quiz.choose(1);
      await tester.pump();
      expect(tester.widget<Shaker>(find.byType(Shaker)).trigger, trigger + 1);
      expect(find.text('fixture'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.label == 'Select word 1',
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Semantics>(
              find.byKey(const ValueKey('vault.quizDisplay.tries')),
            )
            .properties
            .label,
        '2 wrong picks left',
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        calls.where((call) => call.method == 'HapticFeedback.vibrate'),
        isNotEmpty,
      );
    });

    testWidgets('${platform.name} correct feedback keeps its green check', (
      tester,
    ) async {
      final rig = QuizRig();
      addTearDown(() => rig.dispose(tester));
      await mountQuiz(tester, rig, platform);
      await rig.quiz.choose(1);
      await tester.pump(const Duration(milliseconds: 520));
      await tester.pump();
      expect(
        tester.widget<Text>(find.text('fixture')).style?.color,
        VaultColors.light.inkSecondary,
      );
      rig.native.feedback = QuizFeedback.correct;
      await rig.quiz.choose(1);
      await tester.pump();
      expect(
        tester.widget<Text>(find.text('sample')).style?.color,
        VaultColors.light.ok,
      );
      expect(
        find.descendant(of: option(1), matching: find.byIcon(VaultIcons.check)),
        findsOneWidget,
      );
      expect(
        tester.widget<Text>(find.text('fixture')).style?.color,
        VaultColors.light.inkSecondary,
      );
    });
  }
}
