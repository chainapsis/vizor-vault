import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_dismiss_dock.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_text_action.dart';

import 'support/keyboard_geometry_fixture.dart';

const _channel = MethodChannel('com.keplr.vizor.vault/keyboard_toolbar');
const _primary = ValueKey('public-primary-action');
const _secondary = ValueKey('public-secondary-action');
Finder get _dismiss => find.bySemanticsIdentifier('vault.keyboard.dismiss');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <MethodCall>[];
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    calls.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
  });

  Future<FocusNode> mount(
    WidgetTester tester, {
    bool secondary = false,
    bool reduced = false,
    bool ordinary = false,
    bool suppressSuggestions = false,
    bool allowDismiss = true,
    double dockPadding = 24,
    TargetPlatform platform = TargetPlatform.iOS,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 812)
      ..padding = const FakeViewPadding(top: 50, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    final focus = FocusNode();
    final input = VaultPasswordController.passphraseAccount();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      input.dispose();
      focus.dispose();
      tester.view.reset();
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      debugDefaultTargetPlatformOverride = null;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        builder: (_, child) => VaultKeyboardToolbar(child: child!),
        home: StepScaffold(
          animateContent: false,
          dockHorizontalPadding: dockPadding,
          title: 'Public keyboard fixture',
          content: [
            if (ordinary)
              TextField(focusNode: focus)
            else
              VaultSecretTextField(
                label: 'Extra word',
                controller: input,
                focusNode: focus,
                enabled: true,
                showPasswordSuggestions: !suppressSuggestions,
                showKeyboardDismissAction: allowDismiss,
              ),
          ],
          actions: [
            VaultButton(key: _primary, label: 'Continue', onPressed: () {}),
            if (secondary)
              VaultTextAction(
                key: _secondary,
                label: 'Use a PIN',
                onPressed: () {},
              ),
          ],
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    return focus;
  }

  double progress(WidgetTester tester) => tester
      .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
      .progress;

  Future<void> inset(WidgetTester tester, double value) async {
    tester.view.viewInsets = FakeViewPadding(bottom: value);
    await tester.pump();
  }

  testWidgets('the full dismiss control is tappable inside the dock bounds', (
    tester,
  ) async {
    var dismissed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 375,
              child: KeyboardDismissScope(
                progress: 1,
                enabled: true,
                onDismiss: () => dismissed++,
                child: const VaultKeyboardDismissDock(
                  child: SizedBox(height: 54),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final rect = tester.getRect(_dismiss);
    expect(
      rect.right,
      tester.getRect(find.byType(VaultKeyboardDismissDock)).right - 11,
    );
    for (final point in [
      rect.centerRight - const Offset(2, 0),
      rect.centerLeft + const Offset(2, 0),
      rect.topCenter + const Offset(0, 2),
      rect.bottomCenter - const Offset(0, 2),
    ]) {
      await tester.tapAt(point);
      await tester.pumpAndSettle();
    }
    expect(dismissed, 4);
  });

  testWidgets('an opted-out full-bleed dock retains its entire width', (
    tester,
  ) async {
    await mount(tester, allowDismiss: false, dockPadding: 0);
    expect(tester.getRect(find.byKey(_primary)).left, 0);
    expect(tester.getSize(find.byKey(_primary)).width, 375);
    await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
    await inset(tester, 300);
    await tester.pumpAndSettle();
    expect(progress(tester), 0);
    expect(tester.getSize(find.byKey(_primary)).width, 375);
    expect(tester.getRect(find.byKey(_primary)).height, 54);
    expect(_dismiss, findsNothing);
  });

  for (final secondary in [false, true]) {
    testWidgets(
      'one geometry owns the action and check at every frame: secondary=$secondary',
      (tester) async {
        await mount(tester, secondary: secondary);
        await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
        for (final value in [0.0, 60.0, 180.0, 290.0, 300.0]) {
          await inset(tester, value);
          final p = progress(tester);
          expect(p, closeTo(value / 300, .001));
          expect(
            tester
                .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
                .enabled,
            value == 300,
          );
          final last = tester.getRect(
            find.byKey(secondary ? _secondary : _primary),
          );
          expect(last.width, closeTo(327 - (secondary ? 128 : 64) * p, .01));
          if (secondary) {
            expect(tester.getRect(find.byKey(_primary)).width, 327);
            expect(last.center.dx, closeTo(187.5, .01));
          }
          await tester.pump(const Duration(milliseconds: 180));
          expect(
            progress(tester),
            p,
            reason: 'Elapsed time cannot move the dock',
          );
        }
        expect(_dismiss, findsOneWidget);
        final control = tester.getRect(_dismiss);
        final action = tester.getRect(
          find.byKey(secondary ? _secondary : _primary),
        );
        expect(control.size, const Size(48, 48));
        expect(control.right, closeTo(375 - 11, .01));
        expect(control.bottom, closeTo(812 - 300 - 16, .01));
        expect(control.left - action.right, closeTo(29, .01));
        expect(calls.every((call) => call.arguments == null), isTrue);
        expect(
          calls.every(
            (call) => const {
              'attachKeyboardFrame',
              'prepareSecretInput',
            }.contains(call.method),
          ),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'reversal follows keyboard travel without an independent animation',
    (tester) async {
      await mount(tester);
      await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
      await inset(tester, 180);
      final before = progress(tester);
      expect(before, closeTo(.6, .001));
      await announceKeyboardFrame(tester, startInset: 180, endInset: 0);
      expect(progress(tester), before);
      await inset(tester, 90);
      expect(progress(tester), closeTo(.3, .001));
      await tester.pump(const Duration(milliseconds: 32));
      expect(progress(tester), closeTo(.3, .001));
      await announceKeyboardFrame(tester, startInset: 90, endInset: 340);
      expect(progress(tester), closeTo(.3, .001));
      await inset(tester, 215);
      expect(progress(tester), closeTo(.65, .001));
      await inset(tester, 340);
      await tester.pumpAndSettle();
      expect(progress(tester), 1);
      expect(_dismiss, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final ordinary in [false, true]) {
    testWidgets('Done only unfocuses and keeps the draft: ordinary=$ordinary', (
      tester,
    ) async {
      final focus = await mount(
        tester,
        ordinary: ordinary,
        suppressSuggestions: !ordinary,
      );
      tester.testTextInput.enterText('Public fixture');
      await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
      await inset(tester, 300);
      await tester.pumpAndSettle();
      expect(_dismiss, findsOneWidget);
      final edits = tester.testTextInput.log.length;
      await tester.tap(_dismiss);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isFalse);
      expect(progress(tester), 1, reason: 'Done waits for OS closing travel');
      expect(
        tester
            .widget<KeyboardDismissScope>(find.byType(KeyboardDismissScope))
            .enabled,
        isFalse,
      );
      await announceKeyboardFrame(tester, startInset: 300, endInset: 0);
      await inset(tester, 150);
      expect(progress(tester), closeTo(.5, .001));
      await inset(tester, 0);
      expect(_dismiss, findsNothing);
      expect(progress(tester), 0);
      expect(
        tester.testTextInput.log
            .skip(edits)
            .any((call) => call.method == 'TextInput.performAction'),
        isFalse,
      );
      expect(
        calls.where((call) => call.method == 'prepareSecretInput').length,
        ordinary ? 0 : 1,
      );
    });
  }

  testWidgets('Reduce Motion also follows the OS keyboard geometry', (
    tester,
  ) async {
    await mount(tester, reduced: true);
    await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
    await inset(tester, 300);
    await tester.pump();
    expect(progress(tester), 1);
    expect(tester.getSize(find.byKey(_primary)).width, 263);
    await announceKeyboardFrame(tester, startInset: 300, endInset: 0);
    await inset(tester, 240);
    expect(progress(tester), closeTo(.8, .001));
    expect(
      tester.getSize(find.byKey(_primary)).width,
      closeTo(327 - 64 * .8, .01),
    );
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('disabled dismiss and Android never reserve space: $platform', (
      tester,
    ) async {
      await mount(tester, platform: platform, allowDismiss: false);
      await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
      await inset(tester, 300);
      await tester.pumpAndSettle();
      expect(progress(tester), 0);
      expect(tester.getSize(find.byKey(_primary)).width, 327);
      expect(_dismiss, findsNothing);
    });
  }

  testWidgets(
    'inactivity immediately removes control and its accessible action',
    (tester) async {
      await mount(tester);
      await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
      await inset(tester, 300);
      await tester.pumpAndSettle();
      expect(_dismiss, findsOneWidget);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(progress(tester), 0);
      expect(_dismiss, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
