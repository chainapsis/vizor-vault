import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/state/pin_shuffle_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/vault_semantic_finders.dart';

void main() {
  testWidgets('cold start, readback after lost reply and failed save', (
    tester,
  ) async {
    var stored = false;
    var complete = false;
    var fail = false;
    var reject = false;
    var writes = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformAppAppearanceClient.channel,
      (call) async {
        if (call.method == 'pinShuffleSetupComplete') complete = true;
        if (call.method.startsWith('pinShuffleSetup')) {
          return {'version': 1, 'enabled': complete};
        }
        if (call.method == 'pinShuffleWrite') {
          writes++;
          if (!reject) stored = call.arguments['enabled'] as bool;
          throw PlatformException(code: 'app_appearance_unavailable');
        }
        if (fail) return {'version': 1, 'enabled': 1};
        return {'version': 1, 'enabled': stored};
      },
    );
    final pref = PinShuffleController();
    addTearDown(pref.dispose);
    expect(await pref.load(), isTrue);
    expect(pref.enabled, isFalse);
    final pending = pref.set(true);
    expect(pref.busy, isTrue);
    expect(await pref.set(false), isFalse);
    expect(await pending, isTrue);
    expect(writes, 1);
    expect(pref.setupComplete, isFalse);
    await pref.markSetupComplete();
    final restart = PinShuffleController();
    addTearDown(restart.dispose);
    expect(await restart.load(), isTrue);
    expect(restart.enabled, isTrue);
    expect(restart.setupComplete, isTrue);
    reject = true;
    expect(await restart.set(false), isFalse);
    expect(restart.enabled, isTrue);
    expect(restart.error, PinShuffleCopy.saveError);
    fail = true;
    expect(await restart.load(), isFalse);
    expect(restart.ready, isTrue);
    expect(restart.enabled, isTrue);
    expect(restart.error, PinShuffleCopy.readError);
    expect(restart.confirmed, isTrue);
    expect(await restart.set(false), isFalse);
    expect(restart.confirmed, isNull);
    expect(writes, 3);
    fail = false;
    expect(await restart.load(), isTrue);
    expect(restart.confirmed, isTrue);
    expect(writes, 3);
  });

  testWidgets('shuffle starts on and persists an explicit opt-out', (
    tester,
  ) async {
    var stored = true;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformAppAppearanceClient.channel,
      (call) async {
        if (call.method == 'pinShuffleWrite') {
          stored = call.arguments['enabled'] as bool;
        }
        if (call.method == 'pinShuffleSetupRead') {
          return {'version': 1, 'enabled': false};
        }
        return {'version': 1, 'enabled': stored};
      },
    );
    final pref = PinShuffleController();
    addTearDown(pref.dispose);
    expect(pref.confirmed, isNull);
    expect(pref.enabled, isTrue);
    expect(await pref.load(), isTrue);
    expect(pref.confirmed, isTrue);
    expect(pref.enabled, isTrue);
    expect(pref.setupComplete, isFalse);
    expect(await pref.set(false), isTrue);
    expect(pref.enabled, isFalse);
    final restart = PinShuffleController();
    addTearDown(restart.dispose);
    expect(await restart.load(), isTrue);
    expect(restart.confirmed, isFalse);
    expect(restart.enabled, isFalse);
  });

  testWidgets(
    'only active prompts consume a failed read and retry after an uncertain write',
    (tester) async {
      var malformed = true;
      var reads = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (call) async {
          if (call.method == 'pinShuffleRead') reads++;
          if (call.method == 'pinShuffleWrite') {
            throw PlatformException(code: 'app_appearance_unavailable');
          }
          return {'version': 1, 'enabled': malformed ? 1 : false};
        },
      );
      final pin = PinShuffleController();
      addTearDown(pin.dispose);
      Future<void> mount(bool enabled) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: PinShuffleScope(
              controller: pin,
              child: Scaffold(
                body: VaultPinKeypad(
                  enabled: enabled,
                  autofocus: true,
                  onDigit: (_) => fail('Unexpected PIN input'),
                  onDelete: () => fail('Unexpected deletion'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      expect(await pin.load(), isFalse);
      await mount(false);
      final shuffled = find.bySemanticsLabel('PIN keypad, digits shuffled.');
      expect(find.text('1'), findsNothing);
      expect(reads, 1);
      await mount(true);
      expect(shuffled, findsOneWidget);
      expect(reads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(true);
      expect(shuffled, findsOneWidget);
      expect(reads, 2);
      await tester.pumpWidget(const SizedBox.shrink());
      malformed = false;
      expect(await pin.load(), isTrue);
      malformed = true;
      expect(await pin.set(true), isFalse);
      expect(pin.confirmed, isNull);
      expect(reads, 4);
      malformed = false;
      await mount(false);
      expect(reads, 4);
      await mount(true);
      expect(reads, 5);
      expect(pin.confirmed, isFalse);
      expect(shuffled, findsNothing);
      expect(find.text('1'), findsOneWidget);
    },
  );

  testWidgets(
    'slots settle on first touch and actions keep their digit identity',
    (tester) async {
      final pref = PinShuffleController()..enabled = true;
      addTearDown(pref.dispose);
      int? last;
      var deleted = false;
      Future<void> mount(
        int prompt, {
        bool enabled = true,
        bool reduced = false,
        bool settle = true,
        bool canDelete = true,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: PinShuffleScope(
              controller: pref,
              child: MediaQuery(
                data: MediaQueryData(disableAnimations: reduced),
                child: Scaffold(
                  body: VaultPinKeypad(
                    key: ValueKey(prompt),
                    autofocus: true,
                    onDigit: (v) => last = v,
                    onDelete: () => deleted = true,
                    enabled: enabled,
                    settle: settle,
                    canDelete: canDelete,
                  ),
                ),
              ),
            ),
          ),
        );
      }

      Finder key(int i) => vaultControl('vault.credential.pin.key.$i');
      Finder getDelete() => vaultControl('vault.credential.pin.delete');
      List<Offset> positions() =>
          List.generate(10, (i) => tester.getCenter(key(i)));
      double alpha() => tester
          .widget<Opacity>(
            find.descendant(of: key(1), matching: find.byType(Opacity)),
          )
          .opacity;
      await mount(1, enabled: false, canDelete: false);
      expect(key(1), findsNothing);
      await mount(1);
      await tester.pump(const Duration(milliseconds: 50));
      expect(alpha(), lessThan(1));
      final before = positions();
      expect(before.toSet(), hasLength(10));
      final del = tester.getCenter(getDelete());
      final bottom = before.where((offset) => offset.dy == del.dy).single;
      expect(bottom.dx, lessThan(del.dx));
      expect(before.where((p) => p.dx == bottom.dx), hasLength(4));
      final touch = await tester.startGesture(before.first);
      await tester.pump();
      expect(alpha(), 1);
      await touch.up();
      expect(last, 0);
      for (var i = 0; i < 10; i++) {
        expect(tester.getSemantics(key(i)).getSemanticsData().label, '$i');
        await tester.tap(key(i));
        expect(last, i);
      }
      await tester.tap(getDelete());
      expect(deleted, isTrue);
      await mount(1, canDelete: false);
      expect(getDelete(), findsNothing);
      expect(positions(), before);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit6);
      expect(last, 6);
      await tester.sendKeyEvent(LogicalKeyboardKey.numpad3);
      expect(last, 3);
      await mount(4, settle: false);
      await tester.pump(const Duration(milliseconds: 50));
      expect(alpha(), 1, reason: 'a first appearance does not move');
      await mount(2, reduced: true);
      expect(positions(), isNot(equals(before)));
      expect(alpha(), 1);
      expect(tester.getCenter(getDelete()), del);
      final second = positions();
      pref.enabled = false;
      await mount(2);
      expect(positions(), second);
      await mount(3);
      expect(tester.getCenter(key(0)), bottom);
      expect(tester.getCenter(key(1)).dx, lessThan(bottom.dx));
    },
  );
}
