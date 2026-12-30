import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';

import 'account_name_product_test.dart' as product;
import 'support/vault_semantic_finders.dart';
import 'support/visual_capture_helpers.dart';
import 'support/keyboard_geometry_fixture.dart';
import 'support/ime_composition.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final (size, hinge, saveChanges) in const [
    (Size(864, 800), Rect.fromLTWH(420, 0, 24, 800), true),
    (Size(1114, 720), Rect.fromLTWH(540, 0, 34, 720), false),
  ]) {
    testWidgets(
      'split name editor keeps focus and returns after ${saveChanges ? 'save' : 'cancel'}',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size
          ..displayFeatures = [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
        addTearDown(tester.view.reset);
        final names = product.ProductAccountDisplayNameStore(
          stored: AccountDisplayName.fromLocalInput('Public Vault'),
        );
        await product.pumpLockedProduct(tester, names);
        await product.openAccountNameEditor(tester);
        final input = vaultControlDescendant<TextField>(
          VaultSemanticIds.settingsNameInput,
        );
        final save = vaultControl(VaultSemanticIds.settingsNameSave);
        final back = vaultControl(VaultSemanticIds.actionBack);
        final last = vaultControl(
          VaultSemanticIds.settingsProfileImageOption('15'),
        );
        void checkPane() {
          for (final target in [
            back,
            find.text('Name and picture'),
            input,
            last,
            save,
          ]) {
            final rect = tester.getRect(target);
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(hinge.left));
          }
        }

        checkPane();
        final before = tester.getRect(save);
        await tester.enterText(input, 'Public renamed');
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        await announceKeyboardFrame(tester, startInset: 0, endInset: 320);
        await tester.pumpAndSettle();
        checkPane();
        expect(tester.widget<TextField>(input).focusNode!.hasFocus, isTrue);
        expect(
          tester.getRect(input).bottom,
          lessThanOrEqualTo(tester.getRect(save).top),
        );
        expect(
          tester.getRect(save).bottom,
          lessThanOrEqualTo(size.height - 320),
        );
        expect(last.hitTestable(), findsNothing);
        await tester.ensureVisible(last);
        await tester.pumpAndSettle();
        expect(last.hitTestable(), findsOneWidget);
        expect(save.hitTestable(), findsOneWidget);
        await tester.ensureVisible(input);
        await tester.pumpAndSettle();
        if (saveChanges) {
          await tester.tap(save);
        } else {
          await tester.tap(find.text('Name and picture'));
          tester.view.resetViewInsets();
          await announceKeyboardFrame(tester, startInset: 320, endInset: 0);
          await tester.pumpAndSettle();
          expect(tester.getRect(save), before);
          await tester.tap(back);
        }
        await product.pumpProductFrames(tester);
        expect(find.byType(WalletNamePage), findsNothing);
        expect(vaultControl(VaultSemanticIds.settingsName), findsOneWidget);
        expect(names.saves, saveChanges ? 1 : 0);
        expect(
          names.stored?.customLabel,
          saveChanges ? 'Public renamed' : 'Public Vault',
        );
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    // Inject Dart editing values. KoreanKeyboardTests in AppFlowUITests.swift
    // exercises replacement ranges with the UIKit software keyboard.
    testWidgets('Dart name handles composing values without echo ($platform)', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final names = product.ProductAccountDisplayNameStore(
        stored: AccountDisplayName.fromLocalInput('Public Vault'),
      );
      await product.pumpLockedProduct(tester, names);
      await product.openAccountNameEditor(tester);
      final input = vaultControlDescendant<TextField>(
        VaultSemanticIds.settingsNameInput,
      );
      await tester.showKeyboard(input);
      final field = tester.widget<TextField>(input);
      expect(field.textCapitalization, TextCapitalization.none);
      final save = find.descendant(
        of: find.byType(WalletNamePage),
        matching: find.byType(VaultButton),
      );
      tester.testTextInput.enterText('   ');
      await tester.pump();
      expect(tester.widget<VaultButton>(save).onPressed, isNull);
      await composeImeSequence(tester, () {
        expect(tester.widget<TextField>(input), same(field));
        expect(tester.widget<VaultButton>(save).onPressed, isNotNull);
        return field.controller!.value;
      }, hangulSequence);
      await tester.tap(vaultControl(VaultSemanticIds.settingsNameSave));
      await product.pumpProductFrames(tester);
      expect(names.saves, 1);
      expect(names.stored?.customLabel, '한글');
    });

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
        await tester.tap(find.text(ScreenCopy.walletNameVisibility));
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

    // Observe Flutter intents and Clipboard.setData. KeyboardToolbarHandlerTests.swift
    // checks that VaultTextExportGuard blocks UIKit export to UIPasteboard.
    testWidgets('Name blocks Flutter clipboard writes via intents ($platform)', (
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
      expect(field.enableInteractiveSelection, platform == TargetPlatform.iOS);
      if (platform == TargetPlatform.iOS) {
        expect(field.controller!.selection.isCollapsed, isTrue);
        expect(field.selectionControls, isA<EmptyTextSelectionControls>());
        field.controller!.selection = const TextSelection(
          baseOffset: 0,
          extentOffset: canary.length,
        );
        // A keyboard shortcut must also be blocked before the frame clears
        // the range, when the Flutter controller still has a selection.
        for (final intent in [
          CopySelectionTextIntent.copy,
          CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
        ]) {
          Actions.invoke(FocusManager.instance.primaryFocus!.context!, intent);
        }
        await tester.pump();
        expect(writes, isEmpty);
        expect(field.controller!.text, canary);
        expect(field.controller!.selection.isCollapsed, isTrue);
      }
      expect(field.contextMenuBuilder, isNull);
    });
  }
}
