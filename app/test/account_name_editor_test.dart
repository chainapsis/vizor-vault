import 'package:vizor_vault/core/copy/model_copy.dart';

import 'dart:async';
import 'dart:ui' show SemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/screens/account_name_editor.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';

Finder _identified(String identifier) => find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.identifier == identifier,
);

final class EditorStore implements AccountDisplayNameClient {
  AccountDisplayName? stored;
  int saves = 0;
  int clears = 0;
  Future<void> Function(AccountDisplayName value)? onSave;
  Future<void> Function()? onClear;

  @override
  Future<AccountDisplayName?> load() async => stored;

  @override
  Future<void> save(AccountDisplayName name) async {
    saves++;
    if (onSave case final handler?) await handler(name);
    stored = name;
  }

  @override
  Future<void> clear() async {
    clears++;
    if (onClear case final handler?) await handler();
    stored = null;
  }
}

Future<void> flushEditor(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pumpAndSettle();
}

void main() {
  late EditorStore store;
  late AccountDisplayNameController controller;
  late List<bool> outcomes;

  setUp(() {
    store = EditorStore();
    controller = AccountDisplayNameController(store);
    outcomes = [];
  });
  tearDown(() => controller.dispose());

  Future<void> host(WidgetTester tester) async {
    var closed = false;
    var saving = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              void finish(bool saved) {
                outcomes.add(saved);
                setState(() => closed = true);
              }

              return closed
                  ? const Text('Editor closed')
                  : VaultSheetContents(
                      title: ScreenCopy.accountNameTitle,
                      closeLabel: ScreenCopy.cancel,
                      closeIdentifier: VaultSemanticIds.settingsNameCancel,
                      onClose: saving || controller.busy
                          ? null
                          : () => finish(false),
                      child: AccountNameEditor(
                        controller: controller,
                        onSavingChanged: (value) =>
                            setState(() => saving = value),
                        onFinished: finish,
                      ),
                    );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('inline name starts from the committed alias', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.runAsync(() => controller.saveLocalInput('로완 금고'));
      await host(tester);
      final input = tester.widget<TextField>(
        find.byKey(const ValueKey('account-name-input')),
      );
      final container = find.bySemanticsIdentifier(
        VaultSemanticIds.settingsNameInput,
      );
      final fieldSemantics = tester.getSemantics(container).getSemanticsData();
      expect(container, findsOneWidget);
      expect(input.controller!.text, '로완 금고');
      expect(fieldSemantics.flagsCollection.isTextField, isTrue);
      expect(fieldSemantics.label, ScreenCopy.accountNameField);
      expect(fieldSemantics.value, '로완 금고');
      expect(fieldSemantics.hasAction(SemanticsAction.tap), isTrue);
      expect(fieldSemantics.hasAction(SemanticsAction.setText), isTrue);
      expect(find.text('Leave blank to use Account 0.'), findsOneWidget);
      expect(find.text('Use Account 0'), findsNothing);
      expect(input.decoration!.hintText, 'Account 0');
      expect(input.autocorrect, isFalse);
      expect(input.enableSuggestions, isFalse);
      expect(input.enableIMEPersonalizedLearning, isFalse);
      expect(input.enableInteractiveSelection, isFalse);
      expect(input.contextMenuBuilder, isNull);
      expect(input.autofillHints, isNull);
      expect(find.byTooltip('Clear name'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('pending inline save is exactly once and cannot be cancelled', (
    tester,
  ) async {
    final pending = Completer<void>();
    store.onSave = (_) => pending.future;
    await host(tester);
    await tester.enterText(
      find.byKey(const ValueKey('account-name-input')),
      '여행용 금고',
    );
    await tester.tap(_identified(VaultSemanticIds.settingsNameSave));
    await tester.pump();
    await tester.tap(_identified(VaultSemanticIds.settingsNameSave));
    await flushEditor(tester);
    expect(store.saves, 1);
    expect(outcomes, isEmpty);
    await tester.tap(_identified(VaultSemanticIds.settingsNameCancel));
    await tester.pump();
    expect(outcomes, isEmpty);
    expect(controller.homeLabel, 'Account 0');
    pending.complete();
    await flushEditor(tester);
    expect(outcomes, [true]);
    expect(controller.homeLabel, '여행용 금고');
  });

  testWidgets(
    'failed save retains uncommitted input without changing the alias',
    (tester) async {
      store.onSave = (_) async => throw StateError('synthetic failure');
      await host(tester);
      await tester.enterText(find.byType(TextField), 'Travel');
      await tester.tap(_identified(VaultSemanticIds.settingsNameSave));
      await flushEditor(tester);
      expect(
        find.text('Account name could not be saved. Try again.'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Travel',
      );
      expect(controller.homeLabel, 'Account 0');
      expect(outcomes, isEmpty);
    },
  );

  testWidgets('invalid names are rejected before persistence', (tester) async {
    await host(tester);
    await tester.enterText(find.byType(TextField), 'x' * 49);
    await tester.tap(_identified(VaultSemanticIds.settingsNameSave));
    await flushEditor(tester);
    expect(
      find.text('This name is too long. Try a shorter name.'),
      findsOneWidget,
    );
    expect(store.saves, 0);
    expect(outcomes, isEmpty);
    await tester.enterText(find.byType(TextField), 'wallet\u202e');
    await tester.tap(_identified(VaultSemanticIds.settingsNameSave));
    await flushEditor(tester);
    expect(
      find.text('Use a single line without control characters.'),
      findsOneWidget,
    );
    expect(store.saves, 0);
  });

  testWidgets(
    'field clear remains a draft until Save acknowledges native removal',
    (tester) async {
      await tester.runAsync(() => controller.saveLocalInput('Travel'));
      final pending = Completer<void>();
      store.onClear = () => pending.future;
      await host(tester);
      await tester.tap(vaultControl(VaultSemanticIds.settingsNameClear));
      await flushEditor(tester);
      expect(store.clears, 0);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '',
      );
      expect(controller.homeLabel, 'Travel');
      expect(outcomes, isEmpty);
      await tester.tap(_identified(VaultSemanticIds.settingsNameSave));
      await flushEditor(tester);
      expect(store.clears, 1);
      expect(controller.homeLabel, 'Travel');
      expect(outcomes, isEmpty);
      pending.complete();
      await flushEditor(tester);
      expect(controller.homeLabel, 'Account 0');
      expect(outcomes, [true]);
    },
  );

  testWidgets('cancel discards input without persisting', (tester) async {
    await host(tester);
    await tester.enterText(find.byType(TextField), 'Draft');
    await tester.tap(_identified(VaultSemanticIds.settingsNameCancel));
    await tester.pumpAndSettle();
    expect(outcomes, [false]);
    expect(store.saves, 0);
    expect(controller.homeLabel, 'Account 0');
  });

  testWidgets('inline editing reflows at 320 and 200 percent with a keyboard', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(320, 740)
      ..devicePixelRatio = 1
      ..viewInsets = const FakeViewPadding(bottom: 300);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await host(tester);
    await tester.enterText(find.byType(TextField), 'Travel');
    await tester.pumpAndSettle();
    await tester.ensureVisible(vaultControl(VaultSemanticIds.settingsNameSave));
    await tester.pumpAndSettle();
    expect(find.text('Save').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
