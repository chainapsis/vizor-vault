import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'account_name_product_test.dart' as product;
import 'support/vault_semantic_finders.dart';
import 'support/visual_capture_helpers.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('live name input keeps local input privacy on $platform', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const canary = 'PatrolNameCanary';
      final writes = <MethodCall>[];
      final messenger = binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') writes.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      // A normal editable field proves that the action and sink are observable.
      final control = TextEditingController(text: canary);
      addTearDown(control.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: TextField(controller: control)),
        ),
      );
      await tester.tap(find.byType(TextField));
      control.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: canary.length,
      );
      await tester.pump();
      Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        CopySelectionTextIntent.copy,
      );
      await tester.pump();
      expect(writes.single.arguments, {'text': canary});
      writes.clear();

      final names = product.ProductAccountDisplayNameStore(
        stored: AccountDisplayName.fromLocalInput(canary),
      );
      await product.pumpLockedProduct(tester, names);
      await product.openAccountNameEditor(tester);
      final input = vaultControlDescendant<TextField>(
        VaultSemanticIds.settingsNameInput,
      );
      await tester.tap(input);
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(input);
      field.controller!.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: canary.length,
      );
      await tester.pump();
      Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        CopySelectionTextIntent.copy,
      );
      await tester.pump();
      expect(writes, isEmpty);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.smartQuotesType, SmartQuotesType.disabled);
      expect(field.smartDashesType, SmartDashesType.disabled);
      expect(
        field.spellCheckConfiguration,
        const SpellCheckConfiguration.disabled(),
      );
      expect(field.autofillHints, isNull);
      expect(field.enableInteractiveSelection, isFalse);
      expect(field.contextMenuBuilder, isNull);
    });
  }
}
