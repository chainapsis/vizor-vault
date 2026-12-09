import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';

import 'account_name_product_test.dart' as product;
import 'support/vault_semantic_finders.dart';
import 'support/visual_capture_helpers.dart';
import 'support/keyboard_geometry_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'name keyboard layout and card focus follow the shared policy on $platform',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(375, 812);
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 34);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          tester.view.reset();
        });
        final names = product.ProductAccountDisplayNameStore(
          stored: AccountDisplayName.fromLocalInput('Public Vault'),
        );
        await product.pumpLockedProduct(tester, names);
        await product.openAccountNameEditor(tester);
        final input = vaultControlDescendant<TextField>(
          VaultSemanticIds.settingsNameInput,
        );
        final field = tester.widget<TextField>(input);
        final card = find
            .ancestor(
              of: input,
              matching: find.byWidgetPredicate(
                (w) => w is DecoratedBox && w.decoration is ShapeDecoration,
              ),
            )
            .first;
        final save = find.descendant(
          of: find.byType(WalletNamePage),
          matching: find.byType(VaultButton),
        );
        final before = tester.getRect(save);
        expect(before.width, 327);
        field.focusNode!.unfocus();
        await tester.pumpAndSettle();
        final rect = tester.getRect(card);
        await tester.tapAt(rect.topLeft + const Offset(8, 8));
        await tester.pumpAndSettle();
        expect(
          field.focusNode!.hasFocus,
          isTrue,
          reason: 'card padding still focuses the name',
        );
        tester.testTextInput.enterText('Public renamed');
        tester.view.padding = const FakeViewPadding(top: 44);
        tester.view.viewInsets = const FakeViewPadding(bottom: 340);
        await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(save).bottom,
          812 - 340 - 12,
          reason: 'Save follows the shared 12pt gap above IME',
        );
        expect(
          tester.getRect(save).width,
          before.width - (platform == TargetPlatform.iOS ? 64 : 0),
        );
        expect(
          find.bySemanticsIdentifier('vault.keyboard.dismiss'),
          platform == TargetPlatform.iOS ? findsOneWidget : findsNothing,
        );
        expect(
          tester.getRect(input).bottom,
          lessThanOrEqualTo(tester.getRect(save).top),
        );
        await tester.tap(find.text('Name and picture'));
        await tester.pumpAndSettle();
        expect(field.focusNode!.hasFocus, isFalse);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(names.saves, 0);
        await tester.tapAt(tester.getRect(card).topLeft + const Offset(8, 8));
        await tester.pumpAndSettle();
        expect(field.focusNode!.hasFocus, isTrue);
        await tester.tap(find.text('Shown only on this phone.'));
        await tester.pumpAndSettle();
        expect(
          field.focusNode!.hasFocus,
          isFalse,
          reason: 'outside the card also dismisses focus',
        );
        expect(tester.testTextInput.hasAnyClients, isFalse);
        tester.view.viewInsets = const FakeViewPadding();
        await announceKeyboardFrame(tester, startInset: 340, endInset: 0);
        tester.view.padding = const FakeViewPadding(top: 44, bottom: 34);
        await tester.pumpAndSettle();
        expect(tester.getRect(save), before);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(
          names.saves,
          1,
          reason: 'outside-tap policy does not consume Save',
        );
        expect(find.byType(WalletNamePage), findsNothing);
      },
    );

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
