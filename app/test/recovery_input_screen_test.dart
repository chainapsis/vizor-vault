import 'support/sheet_exit.dart';

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart' as controls;
import 'package:vizor_vault/core/design/widgets/task_components.dart';

import 'support/vault_semantic_finders.dart';

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/setup/model/recovery_dictionary.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_input_client.dart';
import 'package:vizor_vault/features/setup/screens/recovery_input_screen.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';
import 'package:vizor_vault/features/setup/state/recovery_input_draft.dart';
import 'package:vizor_vault/features/setup/widgets/recovery_entered_words_sheet.dart';

import 'setup_flow_controller_test.dart'
    show ControlledSetupClient, nextMicrotasks;
import 'support/credential_operation_actor.dart';

class InputActor implements RecoveryInputClient {
  final begins = <RecoveryInputBinding>[];
  final cancelled = <RecoveryInputBinding>[];
  final adopted = <int>[];
  Completer<CredentialToken>? beginReply;
  final submitReply = Completer<RecoveryInputSubmit>();
  int submissions = 0;
  @override
  Future<CredentialToken> begin(RecoveryInputBinding binding) async {
    begins.add(binding);
    return beginReply?.future ??
        CredentialToken.parse(Uint8List(32)..fillRange(0, 32, 7))!;
  }

  @override
  Future<RecoveryInputSubmit> submit(
    RecoveryInputBinding binding,
    CredentialToken token,
    RecoveryWordsPayload payload,
  ) {
    submissions++;
    // The client borrows both; the screen owns and erases them after the reply.
    token.borrow((bytes) => bytes.length);
    payload.borrow(adopted.addAll);
    return submitReply.future;
  }

  @override
  Future<void> cancel(RecoveryInputBinding binding) async {
    cancelled.add(binding);
  }
}

Future<(SetupFlowController, ControlledSetupClient)> restoreFlow({
  RecoveryProfile profile = RecoveryProfile.iosKeychain,
}) async {
  final native = ControlledSetupClient();
  final flow = SetupFlowController(native);
  flow.run(RecoveryMode.restore, profile).ignore();
  await nextMicrotasks();
  native.continueReply = Completer()
    ..complete(native.receipt(SetupFlowPhase.restoreInput));
  await flow.continueFlow();
  return (flow, native);
}

Future<void> mount(
  WidgetTester tester,
  SetupFlowController flow,
  InputActor input, {
  PrivacyCoverController? privacy,
  VoidCallback Function(VoidCallback)? register,
}) async {
  Widget screen = RecoveryInputScreen(
    flow: flow,
    frame: flow.publicFrame!,
    client: input,
    onBack: () => unawaited(flow.cancel()),
    registerRetirement: register,
  );
  if (privacy != null) {
    screen = AppPrivacyScope(privacy: privacy, child: screen);
  }
  await tester.pumpWidget(
    MaterialApp(theme: buildAppTheme(Brightness.light), home: screen),
  );
  await tester.pump();
}

Future<void> enterPublicFixture(WidgetTester tester) async {
  // Explicit public dictionary indices, never a user-supplied phrase.
  for (var i = 0; i < 24; i++) {
    final field = tester.widget<VaultSecretTextField>(
      find.byType(VaultSecretTextField),
    );
    field.controller.replaceRecoveryPrefix(recoveryDictionary[i]);
    field.onSubmitted!();
    await tester.pump();
  }
}

Future<bool> paintsInk(CustomPainter painter) async {
  final recorder = ui.PictureRecorder();
  painter.paint(ui.Canvas(recorder), const Size(200, 28));
  final picture = recorder.endRecording();
  final image = await picture.toImage(200, 28);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final bytes = data!.buffer.asUint8List();
  final visible = bytes.any((byte) => byte != 0);
  bytes.fillRange(0, bytes.length, 0);
  image.dispose();
  picture.dispose();
  return visible;
}

Future<RecoveryInputDraft> retainEnteredDraft(WidgetTester tester) async {
  // Public synthetic input: one accepted dictionary index and one prefix.
  final field = tester.widget<VaultSecretTextField>(
    find.byType(VaultSecretTextField),
  );
  field.controller.replaceRecoveryPrefix(recoveryDictionary[0]);
  field.onSubmitted!();
  await tester.pump();
  field.controller.replaceRecoveryPrefix('abil');
  await tester.ensureVisible(find.text('View entered'));
  await tester.tap(find.text('View entered'));
  await tester.pumpAndSettle();
  final draft = tester
      .widget<RecoveryEnteredWordsSheet>(find.byType(RecoveryEnteredWordsSheet))
      .draft;
  expect(draft.count, 1);
  expect(draft.prefix.length, 4);
  return draft;
}

void main() {
  testWidgets('large text leaves room for the active restore word', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 667)
      ..viewInsets = const FakeViewPadding(bottom: 300);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    final (flow, _) = await restoreFlow(profile: RecoveryProfile.androidTee);
    addTearDown(flow.dispose);
    await mount(tester, flow, InputActor());
    await tester.pumpAndSettle();
    expect(find.byType(VaultSecretTextField).hitTestable(), findsOneWidget);
    expect(
      tester.getRect(find.byType(VaultSecretTextField)).bottom,
      lessThan(367),
    );
  });

  for (final terminal in [SetupFlowPhase.cancelled, SetupFlowPhase.failed]) {
    for (final replyFirst in [true, false]) {
      testWidgets(
        'retained restore owner clears for $terminal with replyFirst=$replyFirst',
        (tester) async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          addTearDown(
            () => tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            ),
          );
          final (flow, native) = await restoreFlow(
            profile: RecoveryProfile.androidTee,
          );
          addTearDown(flow.dispose);
          final input = InputActor();
          await mount(tester, flow, input);
          final draft = await retainEnteredDraft(tester);
          final frame = flow.publicFrame!;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          if (!replyFirst) {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
          }
          native.terminations[frame.generation]!.complete(
            SetupFlowSnapshot(
              id: frame.id,
              generation: frame.generation,
              revision: frame.revision! + 1,
              phase: terminal,
              code: terminal == SetupFlowPhase.failed
                  ? 'vault_recovery_interrupted'
                  : null,
            ),
          );
          // Do not pump: a backgrounded app need not receive another frame.
          await nextMicrotasks();
          expect(flow.active, isFalse);
          expect(draft.retired, isTrue);
          expect(draft.count, 0);
          expect(draft.prefix.isEmpty, isTrue);
          expect(draft.wordAt(0) == null, isTrue);
          if (replyFirst) {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
          }
          expect(input.cancelled, hasLength(1));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets(
    'retained restore owner clears before cancelled cleanup settles',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final (flow, native) = await restoreFlow(
        profile: RecoveryProfile.androidTee,
      );
      addTearDown(flow.dispose);
      final input = InputActor();
      await mount(tester, flow, input);
      final draft = await retainEnteredDraft(tester);
      native.cancelReply = Completer<SetupFlowSnapshot>();
      final cancellation = flow.cancel();
      try {
        expect(flow.active, isTrue);
        expect(draft.retired, isTrue);
        expect(draft.count, 0);
        expect(draft.prefix.isEmpty, isTrue);
      } finally {
        native.cancelReply!.complete(
          native.receipt(SetupFlowPhase.cancelled, revision: 4),
        );
        await cancellation;
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('retained restore owner clears when its flow is replaced', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final (oldFlow, _) = await restoreFlow(profile: RecoveryProfile.androidTee);
    addTearDown(oldFlow.dispose);
    final oldInput = InputActor();
    await mount(tester, oldFlow, oldInput);
    final draft = await retainEnteredDraft(tester);
    final (newFlow, _) = await restoreFlow(profile: RecoveryProfile.androidTee);
    addTearDown(newFlow.dispose);
    await mount(tester, newFlow, InputActor());
    expect(draft.retired, isTrue);
    expect(draft.count, 0);
    expect(draft.prefix.isEmpty, isTrue);
    expect(oldInput.cancelled, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'word 24 stays on input and submission erases every entered word before awaiting native',
    (tester) async {
      final (flow, _) = await restoreFlow();
      final input = InputActor();
      addTearDown(flow.dispose);
      await mount(tester, flow, input);
      await enterPublicFixture(tester);
      expect(find.text('All 24 words entered.'), findsOneWidget);
      final completed = find.byKey(
        const ValueKey('vault.recovery.input.completedCard'),
      );
      expect(completed, findsOneWidget);
      final completedPainter = tester
          .widget<CustomPaint>(
            find.descendant(of: completed, matching: find.byType(CustomPaint)),
          )
          .painter!;
      expect(await tester.runAsync(() => paintsInk(completedPainter)), isTrue);
      expect(input.submissions, 0);
      expect(flow.lastPublicFrame!.phase, SetupFlowPhase.lockChoice);
      await tester.ensureVisible(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      await tester.tap(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      // Even a stale painter retained by the compositor must read the retired
      // owner as blank before another frame or the native reply can arrive.
      expect(await tester.runAsync(() => paintsInk(completedPainter)), isFalse);
      await tester.pump();
      expect(input.submissions, 1);
      expect(flow.saving, isTrue);
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(completed, findsNothing);
      expect(find.text('Enter your secret passphrase'), findsOneWidget);
      expect(find.textContaining(recoveryDictionary[23]), findsNothing);
      expect(input.adopted, hasLength(48));
      input.submitReply.complete(RecoveryInputSubmit.accepted);
      await tester.pump();
      expect(input.submissions, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'screenshot sheet over restore input keeps entered words and submission',
    (tester) async {
      final (flow, _) = await restoreFlow();
      final input = InputActor();
      addTearDown(flow.dispose);
      await mount(tester, flow, input);
      await enterPublicFixture(tester);
      expect(find.text('All 24 words entered.'), findsOneWidget);
      final context = tester.element(find.byType(RecoveryInputScreen));
      unawaited(
        showVaultDetailsSheet<void>(
          context,
          title: ShellCopy.screenshotBlockedTitle,
          child: const Note(ShellCopy.screenshotBlockedBody),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(ShellCopy.screenshotBlockedTitle), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(find.text('All 24 words entered.'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      await tester.tap(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      await tester.pump();
      expect(input.submissions, 1);
      expect(input.adopted, hasLength(48));
      input.submitReply.complete(RecoveryInputSubmit.accepted);
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('split invalid checksum keeps restart and Back in one pane', (
    tester,
  ) async {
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
    final (flow, native) = await restoreFlow();
    final input = InputActor();
    final credentials = CredentialOperationActor();
    final privacy = PrivacyCoverController(credentials, clearInput: () {});
    addTearDown(() async {
      flow.dispose();
      privacy.dispose();
      await credentials.dispose();
    });
    await mount(tester, flow, input, privacy: privacy);
    const first = PrivacyCover(1, 1, PrivacyState.empty);
    credentials.covers.add(first);
    await privacy.acknowledgeFrame(first);
    await tester.pump();
    await enterPublicFixture(tester);
    await tester.tap(
      find.byKey(const ValueKey('vault.recovery.input.continue')),
    );
    input.submitReply.complete(RecoveryInputSubmit.invalidWords);
    await tester.pumpAndSettle();
    final restart = find.byType(controls.VaultButton);
    final back = vaultControl(VaultSemanticIds.actionBack);
    for (final target in [
      find.text("These words don't work"),
      find.text('A word may be wrong or out of order. Enter all 24 again.'),
      restart,
      back,
    ]) {
      final rect = tester.getRect(target);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(420));
    }
    expect(find.byType(VaultSecretTextField), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    final startOver = tester.widget<controls.VaultButton>(restart).onPressed!;
    const cover = PrivacyCover(2, 1, PrivacyState.empty);
    credentials.covers.add(cover);
    await tester.pump();
    expect(tester.widget<controls.VaultButton>(restart).onPressed, isNull);
    startOver();
    await tester.pump();
    expect(input.begins, hasLength(1));
    await privacy.acknowledgeFrame(cover);
    await tester.pumpAndSettle();
    expect(tester.widget<controls.VaultButton>(restart).onPressed, isNotNull);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(native.cancellations, 1);
    expect(input.begins, hasLength(1));
  });

  testWidgets(
    'invalid checksum offers a fresh input operation with no retained words',
    (tester) async {
      final (flow, _) = await restoreFlow();
      final input = InputActor();
      addTearDown(flow.dispose);
      await mount(tester, flow, input);
      await enterPublicFixture(tester);
      await tester.ensureVisible(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      await tester.tap(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      input.submitReply.complete(RecoveryInputSubmit.invalidWords);
      await tester.pump();
      expect(flow.saving, isFalse);
      expect(find.text("These words don't work"), findsOneWidget);
      expect(
        find.text('A word may be wrong or out of order. Enter all 24 again.'),
        findsOneWidget,
      );
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(find.text('Start over'), findsOneWidget);
      await tester.tap(find.text('Start over'));
      await tester.pump();
      expect(input.begins, hasLength(2));
      expect(input.begins[0].operation, isNot(input.begins[1].operation));
      expect(
        tester
            .widget<VaultSecretTextField>(find.byType(VaultSecretTextField))
            .label,
        'Word 1',
      );
      expect(
        tester
            .widget<VaultSecretTextField>(find.byType(VaultSecretTextField))
            .controller
            .isEmpty,
        isTrue,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'closing the entered-word sheet preserves the unfinished prefix and native capability',
    (tester) async {
      final (flow, _) = await restoreFlow();
      final input = InputActor();
      addTearDown(flow.dispose);
      await mount(tester, flow, input);
      var field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[0]);
      field.onSubmitted!();
      await tester.pump();
      field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix('ab');
      await tester.pump();
      await tester.ensureVisible(find.text('View entered'));
      await tester.tap(find.text('View entered'));
      await tester.pumpAndSettle();
      expect(find.text(recoveryDictionary[0]), findsOneWidget);
      expect(field.controller.length, 2);
      await expectSheetExit(
        tester,
        find.descendant(
          of: find.byType(RecoveryEnteredWordsSheet),
          matching: find.text(recoveryDictionary[0]),
        ),
        () async {
          await tester.binding.handlePopRoute();
        },
        surface: find.byType(RecoveryEnteredWordsSheet),
      );
      expect(
        find.byType(RecoveryEnteredWordsSheet, skipOffstage: false),
        findsNothing,
      );
      await tester.pumpAndSettle();
      expect(find.text('ab'), findsOneWidget);
      expect(input.submissions, 0);
      expect(input.begins, hasLength(1));
      expect(flow.publicFrame!.phase, SetupFlowPhase.restoreInput);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'candidates expose ordinal buttons and indexed editing discards the selected tail',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final (flow, _) = await restoreFlow();
      final input = InputActor();
      addTearDown(flow.dispose);
      await mount(tester, flow, input);
      var field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix('aban');
      await tester.pump();
      final candidate = find.bySemanticsLabel('Word suggestion 1');
      final data = tester.getSemantics(candidate).getSemanticsData();
      expect(data.value, isEmpty);
      expect(data.label, 'Word suggestion 1');
      expect(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
        findsNothing,
      );
      await tester.tap(candidate);
      await tester.pump();
      field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[1]);
      field.onSubmitted!();
      await tester.pump();
      field.controller.replaceRecoveryPrefix('ac');
      await tester.pump();
      await tester.ensureVisible(find.text('View entered'));
      await tester.tap(find.text('View entered'));
      await tester.pumpAndSettle();
      final first = find.bySemanticsLabel('Recovery word 1');
      expect(tester.getSemantics(first).getSemanticsData().value, isEmpty);
      await expectSheetExit(
        tester,
        find.descendant(
          of: find.byType(RecoveryEnteredWordsSheet),
          matching: find.text(recoveryDictionary[0]),
        ),
        () async {
          await tester.tap(first);
        },
        surface: find.byType(RecoveryEnteredWordsSheet),
      );
      expect(
        find.byType(RecoveryEnteredWordsSheet, skipOffstage: false),
        findsNothing,
      );
      await tester.pumpAndSettle();
      field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      expect(field.label, 'Word 1');
      expect(field.controller.isEmpty, isTrue);
      expect(find.text('View entered'), findsNothing);
      expect(input.begins, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    },
  );

  for (final closing in [false, true]) {
    testWidgets(
      'owner retirement removes an open entered-word sheet before another frame can retain its words, closing=$closing',
      (tester) async {
        final (flow, _) = await restoreFlow();
        final input = InputActor();
        addTearDown(flow.dispose);
        VoidCallback? retire;
        await mount(
          tester,
          flow,
          input,
          register: (callback) {
            retire = callback;
            return () {};
          },
        );
        final field = tester.widget<VaultSecretTextField>(
          find.byType(VaultSecretTextField),
        );
        field.controller.replaceRecoveryPrefix(recoveryDictionary[0]);
        field.onSubmitted!();
        await tester.pump();
        await tester.ensureVisible(find.text('View entered'));
        await tester.tap(find.text('View entered'));
        await tester.pumpAndSettle();
        expect(find.text(recoveryDictionary[0]), findsOneWidget);
        if (closing) {
          await tester.tapAt(const Offset(10, 10));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 48));
          expect(find.text(recoveryDictionary[0]), findsOneWidget);
        }
        retire!();
        await tester.pump();
        expect(
          find.text(recoveryDictionary[0], skipOffstage: false),
          findsNothing,
        );
        await tester.pumpAndSettle();
        expect(find.text(recoveryDictionary[0]), findsNothing);
        expect(find.text('Entered words'), findsNothing);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.byType(VaultSecretTextField), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('late begin cannot revive a retired editor or retain its token', (
    tester,
  ) async {
    final (flow, _) = await restoreFlow();
    final input = InputActor()..beginReply = Completer<CredentialToken>();
    addTearDown(flow.dispose);
    VoidCallback? retire;
    await mount(
      tester,
      flow,
      input,
      register: (action) {
        retire = action;
        return () {};
      },
    );
    retire!();
    final token = CredentialToken.parse(Uint8List(32)..fillRange(0, 32, 3))!;
    input.beginReply!.complete(token);
    await tester.pump();
    expect(
      input.cancelled.every((b) => identical(b, input.begins.single)),
      isTrue,
    );
    expect(() => token.take(), throwsA(isA<CredentialFailure>()));
    expect(find.byType(VaultSecretTextField), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'existing app-wide cover conceals the exact restore draft and token until release',
    (tester) async {
      final (flow, native) = await restoreFlow();
      final input = InputActor();
      final credentials = CredentialOperationActor();
      final privacy = PrivacyCoverController(credentials, clearInput: () {});
      addTearDown(() async {
        flow.dispose();
        privacy.dispose();
        await credentials.dispose();
      });
      await mount(tester, flow, input, privacy: privacy);
      expect(input.begins, isEmpty);
      const cover = PrivacyCover(1, 1, PrivacyState.empty);
      credentials.covers.add(cover);
      await privacy.acknowledgeFrame(cover);
      await tester.pump();
      expect(input.begins, hasLength(1));
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[0]);
      field.onSubmitted!();
      await tester.pump();
      field.controller.replaceRecoveryPrefix('ab');
      const next = PrivacyCover(2, 1, PrivacyState.empty);
      credentials.covers.add(next);
      expect(field.controller.isEmpty, isFalse);
      await tester.pump();
      expect(native.cancellations, 0);
      expect(input.cancelled, isEmpty);
      expect(find.byType(VaultSecretTextField).hitTestable(), findsNothing);
      await privacy.acknowledgeFrame(next);
      await tester.pump();
      final resumed = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      expect(resumed.controller, same(field.controller));
      expect(resumed.controller.length, 2);
      expect(resumed.label, 'Word 2');
      expect(input.begins, hasLength(1));
      for (var i = 1; i < 24; i++) {
        final current = tester.widget<VaultSecretTextField>(
          find.byType(VaultSecretTextField),
        );
        current.controller.replaceRecoveryPrefix(recoveryDictionary[i]);
        current.onSubmitted!();
        await tester.pump();
      }
      await tester.ensureVisible(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      await tester.tap(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      await tester.pump();
      expect(input.submissions, 1);
      expect(input.adopted, hasLength(48));
      expect(input.adopted.take(4), [0, 0, 0, 1]);
      input.submitReply.complete(RecoveryInputSubmit.accepted);
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final background in [false, true]) {
    testWidgets(
      'restore prefix survives transient inactivity; actual background=$background',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final (flow, native) = await restoreFlow();
        final input = InputActor();
        addTearDown(flow.dispose);
        await mount(tester, flow, input);
        final field = tester.widget<VaultSecretTextField>(
          find.byType(VaultSecretTextField),
        );
        field.controller.replaceRecoveryPrefix(recoveryDictionary[0]);
        field.onSubmitted!();
        await tester.pump();
        field.controller.replaceRecoveryPrefix('abil');
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(field.controller.length, 4);
        expect(find.byType(VaultSecretTextField).hitTestable(), findsNothing);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(native.cancellations, 0);
        expect(input.cancelled, isEmpty);
        if (background) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(field.controller.isEmpty, isTrue);
          expect(native.cancellations, 1);
          expect(input.cancelled, hasLength(1));
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        if (!background) {
          final resumed = tester.widget<VaultSecretTextField>(
            find.byType(VaultSecretTextField),
          );
          expect(resumed.controller, same(field.controller));
          expect(resumed.controller.length, 4);
          expect(resumed.label, 'Word 2');
          expect(input.begins, hasLength(1));
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final background in [false, true]) {
    testWidgets(
      'additional vault restore after public lock, background=$background',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final (flow, native) = await restoreFlow();
        final input = InputActor();
        final credentials = CredentialOperationActor();
        final privacy = PrivacyCoverController(credentials, clearInput: () {});
        addTearDown(() async {
          flow.dispose();
          privacy.dispose();
          await credentials.dispose();
        });
        const prior = PrivacyCover(3, 2, PrivacyState.open);
        credentials.covers.add(prior);
        await privacy.acknowledgeFrame(prior);
        credentials.covers.add(const PrivacyCover.settledLock(5, 3));
        await mount(tester, flow, input, privacy: privacy);
        final field = tester.widget<VaultSecretTextField>(
          find.byType(VaultSecretTextField),
        );
        field.controller.replaceRecoveryPrefix(recoveryDictionary[0]);
        field.onSubmitted!();
        await tester.pump();
        field.controller.replaceRecoveryPrefix('ab');
        const shade = PrivacyCover(6, 3, PrivacyState.locked);
        credentials.covers.add(shade);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.byType(VaultSecretTextField).hitTestable(), findsNothing);
        expect(native.cancellations, 0);
        if (background) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(field.controller.isEmpty, isTrue);
          expect(native.cancellations, 1);
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await privacy.acknowledgeFrame(shade);
        await tester.pump();
        if (!background) {
          final resumed = tester.widget<VaultSecretTextField>(
            find.byType(VaultSecretTextField),
          );
          expect(resumed.label, 'Word 2');
          expect(resumed.controller.length, 2);
          expect(input.begins, hasLength(1));
          expect(native.cancellations, 0);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final (reason, event) in const [
    ('selection retires', PrivacyCover(2, 2, PrivacyState.empty)),
    ('cleanup is unavailable', PrivacyCover(2, 1, PrivacyState.unavailable)),
    ('a new lock settles', PrivacyCover.settledLock(2, 2)),
  ]) {
    testWidgets('restore input retires when native $reason', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final (flow, native) = await restoreFlow();
      final input = InputActor();
      final credentials = CredentialOperationActor();
      final privacy = PrivacyCoverController(credentials, clearInput: () {});
      addTearDown(() async {
        flow.dispose();
        privacy.dispose();
        await credentials.dispose();
      });
      const initial = PrivacyCover(1, 1, PrivacyState.empty);
      credentials.covers.add(initial);
      await privacy.acknowledgeFrame(initial);
      await mount(tester, flow, input, privacy: privacy);
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix('ab');
      credentials.covers.add(event);
      expect(field.controller.isEmpty, isTrue);
      await tester.pump();
      expect(native.cancellations, 1);
      expect(input.cancelled, hasLength(1));
      expect(find.byType(VaultSecretTextField), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'a pending restore-input admission stays usable after a transient interval',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final (flow, native) = await restoreFlow();
      final input = InputActor()..beginReply = Completer<CredentialToken>();
      addTearDown(flow.dispose);
      await mount(tester, flow, input);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      input.beginReply!.complete(
        CredentialToken.parse(Uint8List(32)..fillRange(0, 32, 7))!,
      );
      await tester.pump();
      expect(input.cancelled, isEmpty);
      expect(native.cancellations, 0);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(input.begins, hasLength(1));
      expect(tester.testTextInput.hasAnyClients, isTrue);
      tester.testTextInput.enterText('ab');
      await tester.pump();
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      expect(field.controller.length, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
