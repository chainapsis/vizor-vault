import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/setup/screens/recovery_input_screen.dart';
import 'package:vizor_vault/features/setup/widgets/recovery_word_stack.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard_presence.dart';

import 'recovery_input_screen_test.dart' show InputActor, restoreFlow;
import 'support/vault_semantic_finders.dart';

class _BuildCounts {
  int scaffold = 0;
  int stack = 0;
  int editor = 0;
  int keyboard = 0;
  int letters = 0;

  void record(Element element, bool builtOnce) {
    final widget = element.widget;
    if (widget is StepScaffold) scaffold++;
    if (widget is RecoveryWordStack) stack++;
    if (widget is VaultSecretTextField) editor++;
    if (widget is VaultKeyboard) keyboard++;
    if (widget case Pressable(key: ValueKey<String>(:final value))) {
      if (value.startsWith('key.')) letters++;
    }
  }

  void expectAtMost({
    required int scaffold,
    required int stack,
    required int editor,
    required int keyboard,
    required int letters,
  }) {
    expect(this.scaffold, lessThanOrEqualTo(scaffold), reason: toString());
    expect(this.stack, lessThanOrEqualTo(stack), reason: toString());
    expect(this.editor, lessThanOrEqualTo(editor), reason: toString());
    expect(this.keyboard, lessThanOrEqualTo(keyboard), reason: toString());
    expect(this.letters, lessThanOrEqualTo(letters), reason: toString());
  }

  @override
  String toString() =>
      'scaffold=$scaffold stack=$stack editor=$editor keyboard=$keyboard letters=$letters';
}

void main() {
  testWidgets('recovery typing and motion keep the letter grid and page stable', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 812);
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformAppAppearanceClient.channel,
      (_) async => {'version': 1, 'enabled': true},
    );
    final preference = VaultKeyboardPreference();
    await preference.load();
    final (flow, _) = await restoreFlow();
    final previous = debugOnRebuildDirtyWidget;
    addTearDown(() async {
      debugOnRebuildDirtyWidget = previous;
      await tester.pumpWidget(const SizedBox.shrink());
      preference.dispose();
      flow.dispose();
    });
    final entrance = _BuildCounts();
    debugOnRebuildDirtyWidget = entrance.record;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        builder: (context, child) =>
            VaultKeyboardHost(preference: preference, child: child!),
        home: RecoveryInputScreen(
          flow: flow,
          frame: flow.publicFrame!,
          client: InputActor(),
          onBack: () {},
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(VaultKeyboard), findsOneWidget);
    expect(entrance.letters, 26);
    entrance.expectAtMost(
      scaffold: 3,
      stack: 2,
      editor: 3,
      keyboard: 1,
      letters: 26,
    );
    debugOnRebuildDirtyWidget = previous;
    await tester.pumpAndSettle();

    Future<void> press(String id) async {
      await tester.tap(vaultControl(id));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
    }

    Future<void> key(String id) =>
        press('${VaultSemanticIds.vaultKeyboard}.$id');
    final typing = _BuildCounts();
    debugOnRebuildDirtyWidget = typing.record;
    for (final code in 'abcdef'.codeUnits) {
      await key('key.$code');
    }
    final field = find.byType(VaultSecretTextField);
    expect(tester.widget<VaultSecretTextField>(field).controller.length, 6);
    expect(typing.editor, 6);
    typing.expectAtMost(
      scaffold: 0,
      stack: 0,
      editor: 6,
      keyboard: 2,
      letters: 6,
    );
    debugOnRebuildDirtyWidget = previous;
    for (var i = 0; i < 6; i++) {
      await key('delete');
    }
    await tester.pumpAndSettle();
    final advancing = _BuildCounts();
    debugOnRebuildDirtyWidget = advancing.record;
    for (var word = 1; word <= 2; word++) {
      await key('key.97');
      await press('vault.recovery.input.suggestion.0');
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(
        tester.widget<VaultSecretTextField>(field).recoveryPosition,
        word + 1,
      );
    }
    advancing.expectAtMost(
      scaffold: 2,
      stack: 2,
      editor: 4,
      keyboard: 4,
      letters: 2,
    );
    debugOnRebuildDirtyWidget = previous;
    await tester.pumpAndSettle();
    final sheet = _BuildCounts();
    debugOnRebuildDirtyWidget = sheet.record;
    await press('vault.recovery.input.viewEntered');
    await tester.pumpAndSettle();
    expect(find.byType(VaultKeyboard), findsNothing);
    await press('vault.recovery.input.closeEntered');
    for (var i = 0; i < 50; i++) {
      if (i < 8) {
        expect(find.text('Entered words'), findsOneWidget);
        expect(find.byType(VaultKeyboard), findsNothing);
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(VaultKeyboard), findsOneWidget);
    debugPrint(
      'Recovery builds: entrance $entrance, typing $typing, advancing $advancing, sheet $sheet',
    );
    sheet.expectAtMost(
      scaffold: 5,
      stack: 5,
      editor: 6,
      keyboard: 1,
      letters: 26,
    );
    debugOnRebuildDirtyWidget = previous;
  });
}
