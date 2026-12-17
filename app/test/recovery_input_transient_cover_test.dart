import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_input_client.dart';

import 'recovery_input_screen_test.dart'
    show InputActor, enterPublicFixture, mount, restoreFlow;
import 'setup_flow_controller_test.dart' show nextMicrotasks;
import 'support/credential_operation_actor.dart';

/// Scripted native replies. Records what each exchange would have sent.
class PausingInputActor extends InputActor {
  final beginReplies = <Completer<CredentialToken>>[];
  final submitReplies = <Completer<RecoveryInputSubmit>>[];
  final sentTokens = <List<int>>[];
  final sentIndices = <List<int>>[];
  CredentialToken? lastToken;
  RecoveryWordsPayload? lastPayload;
  int beginCalls = 0;

  @override
  Future<CredentialToken> begin(RecoveryInputBinding binding) {
    begins.add(binding);
    if (beginCalls++ < beginReplies.length) {
      return beginReplies[beginCalls - 1].future;
    }
    return Future.value(
      CredentialToken.parse(Uint8List(32)..fillRange(0, 32, 7))!,
    );
  }

  @override
  Future<RecoveryInputSubmit> submit(
    RecoveryInputBinding binding,
    CredentialToken token,
    RecoveryWordsPayload payload,
  ) {
    submissions++;
    lastToken = token;
    lastPayload = payload;
    // Same borrow as the platform client: encode without taking ownership.
    token.borrow((bytes) => sentTokens.add(List.of(bytes)));
    payload.borrow((bytes) => sentIndices.add(List.of(bytes)));
    final reply = Completer<RecoveryInputSubmit>();
    submitReplies.add(reply);
    return reply.future;
  }
}

const _continue = ValueKey('vault.recovery.input.continue');

Future<void> _tapContinue(WidgetTester tester) async {
  await tester.ensureVisible(find.byKey(_continue));
  await tester.tap(find.byKey(_continue));
  await tester.pump();
}

bool _continueEnabled(WidgetTester tester) =>
    tester
        .widget<Semantics>(
          find
              .ancestor(
                of: find.byKey(_continue),
                matching: find.byType(Semantics),
              )
              .first,
        )
        .properties
        .enabled ??
    true;

void main() {
  tearDown(() {
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  testWidgets(
    'transient-cover refusal of Continue pauses with the same words and capability',
    (tester) async {
      final (flow, native) = await restoreFlow();
      addTearDown(flow.dispose);
      final input = PausingInputActor();
      await mount(tester, flow, input);
      await enterPublicFixture(tester);
      await _tapContinue(tester);
      expect(input.submissions, 1);
      expect(flow.saving, isTrue);

      // The OS cover lands after the tap; native refuses before its token check.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      input.submitReplies.single.completeError(
        const NativeFailure('vault_inactive'),
      );
      await tester.pump();
      await nextMicrotasks();
      expect(flow.active, isTrue, reason: 'Setup must not be cancelled');
      expect(native.cancellations, 0);
      expect(input.cancelled, isEmpty);
      expect(flow.saving, isFalse);
      expect(flow.publicFrame?.phase, SetupFlowPhase.restoreInput);

      // Nothing resubmits automatically, including after the cover lifts.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(input.submissions, 1);
      expect(find.byKey(_continue), findsOneWidget);
      expect(_continueEnabled(tester), isTrue);

      await _tapContinue(tester);
      expect(input.submissions, 2);
      expect(input.begins, hasLength(1), reason: 'No replacement capability');
      expect(input.sentTokens[1], input.sentTokens[0]);
      expect(input.sentIndices[1], input.sentIndices[0]);
      expect(input.sentIndices[1].any((byte) => byte != 0), isTrue);
      input.submitReplies[1].complete(RecoveryInputSubmit.accepted);
      await tester.pump();
      expect(flow.active, isTrue);
      expect(native.cancellations, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final ending in ['paused', 'lockUnconfirmed', 'selectionChanged']) {
    testWidgets('paused submission still retires and cancels on $ending', (
      tester,
    ) async {
      final credentials = CredentialOperationActor();
      final privacy = PrivacyCoverController(credentials, clearInput: () {});
      final (flow, native) = await restoreFlow();
      addTearDown(() async {
        flow.dispose();
        privacy.dispose();
        await credentials.dispose();
      });
      final input = PausingInputActor();
      await mount(tester, flow, input, privacy: privacy);
      const open = PrivacyCover(1, 1, PrivacyState.empty);
      credentials.covers.add(open);
      await privacy.acknowledgeFrame(open);
      await tester.pump();
      await enterPublicFixture(tester);
      await _tapContinue(tester);
      credentials.covers.add(const PrivacyCover(2, 1, PrivacyState.empty));
      await tester.pump();
      input.submitReplies.single.completeError(
        const NativeFailure('vault_inactive'),
      );
      await tester.pump();
      await nextMicrotasks();
      expect(flow.active, isTrue);
      expect(native.cancellations, 0);

      switch (ending) {
        case 'paused':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
        case 'lockUnconfirmed':
          credentials.covers.add(
            const PrivacyCover(3, 1, PrivacyState.lockUnconfirmed),
          );
        case 'selectionChanged':
          credentials.covers.add(const PrivacyCover(3, 2, PrivacyState.empty));
      }
      await tester.pump();
      await nextMicrotasks();
      expect(input.cancelled, hasLength(1));
      expect(native.cancellations, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('a non-cover submit failure still ends setup', (tester) async {
    final (flow, native) = await restoreFlow();
    addTearDown(flow.dispose);
    final input = PausingInputActor();
    await mount(tester, flow, input);
    await enterPublicFixture(tester);
    await _tapContinue(tester);
    input.submitReplies.single.completeError(
      const NativeFailure('vault_cancelled'),
    );
    await tester.pump();
    await nextMicrotasks();
    expect(native.cancellations, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'transient-cover refusal of the first input admission retries after return',
    (tester) async {
      final (flow, native) = await restoreFlow();
      addTearDown(flow.dispose);
      final input = PausingInputActor()
        ..beginReplies.add(Completer<CredentialToken>());
      await mount(tester, flow, input);
      expect(input.begins, hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      input.beginReplies.single.completeError(
        const NativeFailure('vault_inactive'),
      );
      await tester.pump();
      await nextMicrotasks();
      expect(flow.active, isTrue);
      expect(native.cancellations, 0);
      expect(input.begins, hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(input.begins, hasLength(2));
      expect(input.begins[1].operation, isNot(input.begins[0].operation));
      await enterPublicFixture(tester);
      expect(find.byKey(_continue), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final ending in ['paused', 'unmounted']) {
    testWidgets(
      '$ending before the reply erases the in-flight words and capability',
      (tester) async {
        final (flow, _) = await restoreFlow();
        addTearDown(flow.dispose);
        final input = PausingInputActor();
        await mount(tester, flow, input);
        await enterPublicFixture(tester);
        await _tapContinue(tester);
        final payload = input.lastPayload!;
        final token = input.lastToken!;
        expect(payload.borrow((bytes) => bytes.any((b) => b != 0)), isTrue);
        if (ending == 'paused') {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
        } else {
          await tester.pumpWidget(const SizedBox.shrink());
        }
        await tester.pump();
        // No reply has arrived; nothing may keep the submitted words.
        expect(() => payload.borrow((_) {}), throwsA(isA<CredentialFailure>()));
        expect(() => token.borrow((_) {}), throwsA(isA<CredentialFailure>()));
        input.submitReplies.single.completeError(
          const NativeFailure('vault_inactive'),
        );
        await tester.pump();
        await nextMicrotasks();
        expect(() => token.borrow((_) {}), throwsA(isA<CredentialFailure>()));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
