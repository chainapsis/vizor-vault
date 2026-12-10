import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/features/setup/model/recovery_dictionary.dart';
import 'package:vizor_vault/features/setup/native/recovery_input_client.dart';

import 'recovery_input_screen_test.dart'
    show InputActor, enterPublicFixture, mount, restoreFlow;

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final impacts = <Object?>[];
  final announcements = <String>[];
  setUp(() {
    impacts.clear();
    announcements.clear();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') impacts.add(call.arguments);
      return null;
    });
    messenger.setMockDecodedMessageHandler(SystemChannels.accessibility, (
      event,
    ) async {
      if (event is Map && event['type'] == 'announce') {
        announcements.add((event['data'] as Map)['message'] as String);
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockDecodedMessageHandler(SystemChannels.accessibility, null);
  });

  testWidgets(
    'keyboard and suggestion acceptance each announce only the ordinal and haptic once',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final (flow, _) = await restoreFlow();
      addTearDown(flow.dispose);
      await mount(tester, flow, InputActor());
      var field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[0]);
      field.onSubmitted!();
      await tester.pump();
      field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix(recoveryDictionary[1]);
      await tester.pump();
      await tester.tap(
        find.bySemanticsIdentifier('vault.recovery.input.suggestion.0'),
      );
      await tester.pump();
      expect(impacts, [
        'HapticFeedbackType.mediumImpact',
        'HapticFeedbackType.mediumImpact',
      ]);
      expect(announcements, ['Word 1 accepted.', 'Word 2 accepted.']);
      for (final word in recoveryDictionary.take(2)) {
        expect(announcements.any((value) => value.contains(word)), isFalse);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
    },
  );

  testWidgets(
    'invalid prefix announces fixed guidance without the typed value',
    (tester) async {
      final (flow, _) = await restoreFlow();
      addTearDown(flow.dispose);
      await mount(tester, flow, InputActor());
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      field.controller.replaceRecoveryPrefix('zzzz');
      field.onSubmitted!();
      await tester.pump();
      expect(announcements, ['Choose a matching word or keep typing.']);
      expect(announcements.any((value) => value.contains('zzzz')), isFalse);
      expect(impacts, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'word 24 and checksum rejection each announce one value-free result',
    (tester) async {
      final (flow, _) = await restoreFlow();
      final input = InputActor();
      addTearDown(flow.dispose);
      await mount(tester, flow, input);
      await enterPublicFixture(tester);
      expect(impacts, hasLength(24));
      expect(announcements, hasLength(24));
      expect(announcements.last, 'Word 24 accepted. All 24 words entered.');
      expect(
        find.byKey(const ValueKey('vault.recovery.input.completedCard')),
        findsOneWidget,
      );
      announcements.clear();
      await tester.ensureVisible(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      await tester.tap(
        find.byKey(const ValueKey('vault.recovery.input.continue')),
      );
      input.submitReply.complete(RecoveryInputSubmit.invalidWords);
      await tester.pump();
      expect(announcements, [
        "These words don't form a valid secret passphrase.",
      ]);
      expect(find.text('Start over'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
