import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';

import 'support/vault_semantic_finders.dart';

void main() {
  test(
    'local editing accepts bounded visible ASCII only and respects retirement',
    () {
      final editor = VaultPasswordController();
      addTearDown(editor.dispose);
      for (final code in [null, 0, 32, 127, 233, 0x10000]) {
        expect(editor.editPassword(code), isFalse);
      }
      for (var i = 0; i < 64; i++) {
        expect(editor.editPassword(65), isTrue);
      }
      expect(editor.editPassword(66), isFalse);
      expect(editor.editPassword(null), isTrue);
      expect(editor.editPassword(66), isTrue);
      final bytes = editor.takeBytes();
      try {
        expect(bytes.length, 64);
        expect(bytes.last, 66);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
      expect(editor.isEmpty, isTrue);
      expect(editor.editPassword(65), isFalse);
      final passphrase = VaultPasswordController.passphraseAccount();
      addTearDown(passphrase.dispose);
      expect(passphrase.editPassword(0x20), isTrue);
      expect(passphrase.editPassword(65), isTrue);
      expect(passphrase.editPassword(0x1f), isFalse);
      expect(passphrase.editPassword(0x7f), isFalse);
      final recovery = VaultPasswordController.recoveryWord();
      addTearDown(recovery.dispose);
      expect(recovery.editPassword(97), isTrue); // 'a'
      expect(recovery.editPassword(65), isFalse); // 'A' rejected
      expect(recovery.editPassword(0x20), isFalse); // space rejected
      expect(recovery.editPassword(49), isFalse); // '1' rejected
      for (var i = 0; i < 7; i++) {
        expect(recovery.editPassword(98), isTrue);
      }
      expect(recovery.editPassword(99), isFalse); // max 8 chars
    },
  );

  testWidgets(
    'Vault keyboard starts on and a lost opt-out reply does not replay the write',
    (tester) async {
      var stored = true, invalid = false, writes = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (call) async {
          if (call.method == 'vaultKeyboardWrite') {
            writes++;
            stored = call.arguments['enabled'] as bool;
            throw PlatformException(code: 'app_appearance_unavailable');
          }
          return {'version': 1, 'enabled': invalid ? 1 : stored};
        },
      );
      final pref = VaultKeyboardPreference();
      addTearDown(pref.dispose);
      expect(pref.enabled, isNull);
      expect(pref.useVaultKeyboard, isTrue);
      await pref.load();
      expect(pref.enabled, isTrue);
      expect(pref.useVaultKeyboard, isTrue);
      final change = pref.set(false);
      await pref.set(true);
      await change;
      expect(pref.enabled, isFalse);
      expect(writes, 1);
      final restart = VaultKeyboardPreference();
      addTearDown(restart.dispose);
      await restart.load();
      expect(restart.enabled, isFalse);
      expect(restart.useVaultKeyboard, isFalse);
      invalid = true;
      await restart.load();
      expect(restart.enabled, isNull);
      expect(restart.useVaultKeyboard, isTrue);
    },
  );

  testWidgets(
    'at 200% the toolbar stays fixed while Shift preserves the scrolled row',
    (tester) async {
      int? typed;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Center(
            child: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: SizedBox(
                width: 320,
                height: 301,
                child: VaultKeyboard(
                  onKey: (code) => typed = code,
                  onDelete: () {},
                  onSystemKeyboard: () {},
                ),
              ),
            ),
          ),
        ),
      );
      Finder key(String id) => vaultControl('vault.credential.keyboard.$id');
      Future<void> press(String id) async {
        await tester.tap(key(id));
        await tester.pump();
      }

      final system = key('system');
      final toolbar = tester.getRect(system);
      expect(toolbar.height, 44);
      expect(find.text('Vault keyboard'), findsNothing);
      expect(tester.getSize(find.text('System keyboard')).height, lessThan(40));
      expect(system.hitTestable(), findsOneWidget);
      final list = Scrollable.of(tester.element(key('key.113'))).position;
      expect(list.viewportDimension, 173);
      expect(list.maxScrollExtent, 235);
      final bottom = tester.getCenter(key('delete')).dy;
      for (final id in ['shift', 'page.0', 'page.1', 'page.2']) {
        expect(tester.getCenter(key(id)).dy, bottom);
      }
      list.jumpTo(list.maxScrollExtent);
      await tester.pump();
      expect(tester.getRect(system), toolbar);
      final m = tester.getRect(key('key.109'));
      await press('shift');
      expect(list.pixels, 235);
      expect(tester.getRect(key('key.77')), m);
      await press('key.77');
      expect(typed, 77);
      expect(list.pixels, 235);
      expect(tester.getRect(key('key.109')), m);
      for (final (id, first, extent) in [
        ('page.2', 34, 99),
        ('page.1', 49, 235),
        ('page.0', 113, 235),
        ('page.2', 34, 99),
        ('return', 113, 235),
      ]) {
        await press(id);
        expect(list.pixels, 0);
        expect(list.maxScrollExtent, extent);
        expect(key('key.$first').hitTestable(), findsOneWidget);
        list.jumpTo(list.maxScrollExtent);
        await tester.pump();
        if (first == 34) {
          expect(key('key.126').hitTestable(), findsOneWidget);
          expect(tester.getCenter(key('return')).dy, bottom);
        }
      }
    },
  );

  testWidgets('the system switch is the first control in keyboard traversal', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: VaultKeyboard(
          onKey: (_) {},
          onDelete: () {},
          onSystemKeyboard: () {},
        ),
      ),
    );
    expect(find.text('Vault keyboard'), findsOneWidget);
    const base = VaultSemanticIds.vaultKeyboard;
    final controls = tester.semantics
        .simulatedAccessibilityTraversal()
        .map((node) => node.getSemanticsData())
        .where((data) => data.identifier.startsWith('$base.'));
    expect(controls.first.identifier, '$base.system');
    expect(
      controls.first.label,
      'Use system keyboard for this entry. Clears what you typed.',
    );
    expect(controls.map((data) => data.identifier), contains('$base.key.113'));
  });

  for (final theme in Brightness.values) {
    testWidgets('held Vault keys keep their pixels in ${theme.name}', (
      tester,
    ) async {
      final panel = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(theme),
          home: Center(
            child: RepaintBoundary(
              key: panel,
              child: SizedBox(
                width: 390,
                height: VaultKeyboard.height(390, 1),
                child: VaultKeyboard(
                  onKey: (_) {},
                  onDelete: () {},
                  onSystemKeyboard: () {},
                ),
              ),
            ),
          ),
        ),
      );
      for (final id in [
        'key.114',
        'delete',
        'shift',
        'shift',
        'page.0',
        'page.1',
        'key.49',
        'page.2',
        'key.34',
        'return',
      ]) {
        final key = vaultControl('vault.credential.keyboard.$id');
        await tester.pumpAndSettle();
        final surface = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(panel),
        );
        final idle = await surface.toImage();
        try {
          final gesture = await tester.startGesture(tester.getCenter(key));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 40));
          await expectLater(
            find.byKey(panel),
            matchesReferenceImage(idle),
            reason: id,
          );
          await gesture.up();
          await tester.pump();
        } finally {
          idle.dispose();
        }
      }
    });
  }

  for (final width in [320.0, 375.0, 393.0]) {
    testWidgets('all 94 public key labels are reachable at $width', (
      tester,
    ) async {
      int? actual;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Center(
            child: MediaQuery(
              data: MediaQueryData(
                disableAnimations: true,
                textScaler: TextScaler.linear(width == 320 ? 2 : 1),
              ),
              child: SizedBox(
                width: width,
                height: 300,
                child: VaultKeyboard(
                  onKey: (code) => actual = code,
                  onDelete: () => actual = null,
                  onSystemKeyboard: () {},
                ),
              ),
            ),
          ),
        ),
      );
      Future<void> press(String id) async {
        final key = vaultControl('vault.credential.keyboard.$id');
        await tester.ensureVisible(key);
        await tester.pump();
        expect(tester.getSize(key).shortestSide, greaterThanOrEqualTo(48));
        await tester.tap(key);
        await tester.pump();
      }

      final seen = <int>{};
      for (final page in [0, 1, 2]) {
        await press('page.$page');
        final codes = [
          for (int code = 33; code <= 126; code++)
            if (vaultControl('vault.credential.keyboard.key.$code')
                .evaluate()
                .isNotEmpty)
              code,
        ];
        for (final code in codes) {
          await press('key.$code');
          expect(actual, code);
          expect(seen.add(code), isTrue);
          if (page == 0) {
            await press('shift');
            await press('key.${code - 32}');
            expect(actual, code - 32);
            expect(seen.add(code - 32), isTrue);
          }
        }
      }
      expect(seen.length, 94);
      await press('delete');
      expect(actual, isNull);
      expect(tester.testTextInput.hasAnyClients, isFalse);
    });
  }
}
