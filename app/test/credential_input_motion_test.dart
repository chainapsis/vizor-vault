import 'dart:async';

import 'package:vizor_vault/core/design/widgets/vault_logo.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/settings/state/pin_shuffle_controller.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';
import 'support/vault_semantic_finders.dart';

const _operation =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _frame = Duration(milliseconds: 16);

// Public synthetic input only; never a stored vault credential.
const _password = 'public9!';

Finder get _keyboard => find.byType(VaultKeyboard);
Finder get _submit => find.byType(VaultButton);
Finder get _field => find.byType(VaultSecretTextField);
Finder _key(String id) => vaultControl('${VaultSemanticIds.vaultKeyboard}.$id');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(CredentialOperationActor, CredentialRouteController)> mount(
    WidgetTester tester, {
    TargetPlatform platform = TargetPlatform.iOS,
    CredentialMethod method = CredentialMethod.password,
    bool reduced = false,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 812)
      ..padding = const FakeViewPadding(top: 50, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
    if (reduced) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
    }
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformAppAppearanceClient.channel,
      (_) async => {'version': 1, 'enabled': true},
    );
    final keyboard = VaultKeyboardPreference();
    await keyboard.load();
    final shuffle = PinShuffleController()..enabled = true;
    final native = CredentialOperationActor();
    final controller = CredentialRouteController(
      native,
      vaultKeyboard: () => keyboard,
      contextFor: CredentialContext.new,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      keyboard.dispose();
      shuffle.dispose();
      await native.dispose();
      tester.view.reset();
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    });
    await tester.pumpWidget(
      PinShuffleScope(
        controller: shuffle,
        child: MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: platform),
          builder: (_, child) => VaultKeyboardToolbar(
            child: CredentialRoutePresenter(
              credentials: controller,
              child: child!,
            ),
          ),
          home: const Scaffold(body: Text('Public route')),
        ),
      ),
    );
    unawaited(
      controller
          .run(
            _operation,
            CredentialFlow.unlock,
            () async => native.need(_operation, method: method),
          )
          .then((_) {}, onError: (_) {}),
    );
    // Admission, the prompt, then the keyboard it asks for.
    await tester.pump();
    await tester.pump();
    await tester.pump();
    return (native, controller);
  }

  Future<void> type(WidgetTester tester) async {
    for (final code in _password.codeUnits) {
      final id = 'key.$code';
      if (_key(id).evaluate().isEmpty) {
        await tester.tap(_key('page.1'));
        await tester.pump();
      }
      await tester.tap(_key(id));
      await tester.pump();
    }
  }

  void joined(WidgetTester tester, {required double previous}) {
    final top = tester.getTopLeft(_keyboard).dy;
    // The dock rests on the panel, or on the safe area before it arrives.
    expect(tester.getBottomLeft(_submit.last).dy, lessThanOrEqualTo(top + .01));
    expect(top, lessThanOrEqualTo(previous + .01));
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets('${platform.name} Vault keyboard rises with the form', (
      tester,
    ) async {
      await mount(tester, platform: platform);
      var top = tester.getTopLeft(_keyboard).dy;
      expect(top, closeTo(812, .01), reason: 'starts below the window');
      // The entering page has its own short rise. Measure inside that page.
      double inPage(Finder finder) =>
          tester.getTopLeft(finder).dy -
          tester.getTopLeft(find.byType(VaultKeyboardLayout)).dy;
      var button = inPage(_submit);
      final resting = button;
      var fieldTop = inPage(_field);
      var paired = 0, frames = 0;
      while (tester.binding.hasScheduledFrame && frames < 60) {
        final before = top;
        await tester.pump(_frame);
        joined(tester, previous: before);
        top = tester.getTopLeft(_keyboard).dy;
        final next = inPage(_submit);
        // Past the bottom safe area both travel by exactly the same distance.
        if (before <= 778) {
          expect(next - button, closeTo(top - before, .01));
          if (top != before) paired++;
        }
        button = next;
        final field = inPage(_field);
        expect(field, lessThanOrEqualTo(fieldTop + .01));
        fieldTop = field;
        frames++;
        if (top == before && frames > 25) break;
      }
      expect(paired, greaterThan(3));
      expect(button, lessThan(resting));
      expect(
        top,
        closeTo(778 - VaultKeyboard.height(375, 1), .01),
        reason: 'the resting layout is unchanged',
      );
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('submit lowers the keyboard and a retry raises it again', (
    tester,
  ) async {
    final (native, _) = await mount(tester);
    await tester.pumpAndSettle();
    final open = tester.getTopLeft(_keyboard).dy;
    await type(tester);
    final reply = Completer<CredentialStep>();
    native.onSubmit = (_, _) => reply.future;
    await tester.tap(_submit);
    await tester.pump();
    // The first tick starts the clock.
    await tester.pump();
    await tester.pump(_frame * 5);
    final leaving = tester.getTopLeft(_keyboard).dy;
    expect(leaving, greaterThan(open));
    // A leaving keyboard is paint only.
    expect(_keyboard.hitTestable(), findsNothing);
    reply.complete(
      native.need(
        _operation,
        method: CredentialMethod.password,
        feedback: CredentialFeedback.mismatch,
      ),
    );
    await tester.pump();
    await tester.pump();
    // The replacement prompt continues from the painted position.
    expect(tester.getTopLeft(_keyboard).dy, closeTo(leaving, 20));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_keyboard).dy, open);
    expect(_key('key.113').hitTestable(), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('PIN takes its final layout while the keyboard leaves', (
    tester,
  ) async {
    final (_, controller) = await mount(tester);
    await tester.pumpAndSettle();
    final open = tester.getTopLeft(_keyboard).dy;
    unawaited(controller.perform(CredentialAction.switchToPin));
    await tester.pump();
    final keypad = find.byType(VaultPinKeypad);
    // Only paint moves. The closing panel must not resize or move the slot.
    final slot = find
        .ancestor(of: keypad, matching: find.byType(FadeTransition))
        .first;
    final resting = tester.getRect(slot);
    expect(tester.getRect(keypad), resting.shift(const Offset(0, 32)));
    await tester.pump(_frame * 4);
    expect(tester.getTopLeft(_keyboard).dy, greaterThan(open));
    expect(tester.getRect(slot), resting);
    expect(
      tester.getTopLeft(keypad).dy,
      inExclusiveRange(resting.top, resting.top + 32),
    );
    await tester.pumpAndSettle();
    expect(_keyboard, findsNothing);
    expect(tester.getRect(keypad), resting);
    expect(tester.binding.hasScheduledFrame, isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the keyboard finishes leaving after its prompt is cancelled', (
    tester,
  ) async {
    final (_, controller) = await mount(tester);
    await tester.pumpAndSettle();
    unawaited(controller.revoke(_operation));
    await tester.pump();
    await tester.pump(_frame * 3);
    expect(_field, findsNothing);
    expect(_keyboard, findsOneWidget);
    await tester.pumpAndSettle();
    expect(_keyboard, findsNothing);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'mini keeps the unlock logo through keyboard handoff and dismissal',
    (tester) async {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.runAsync(() async {
        await loadCaptureFonts();
        await loadIosCaptureFonts(useSdkTestFont: true);
      });
      await mount(tester);
      await tester.pumpAndSettle();
      void visible() {
        final logo = find.byType(VaultLogoMetal);
        expect(
          tester
              .element(logo)
              .findAncestorWidgetOfExactType<Opacity>()!
              .opacity,
          1,
        );
        expect(Scrollable.of(tester.element(logo)).position.pixels, 0);
        expect(tester.getTopLeft(logo).dy, greaterThanOrEqualTo(50));
      }

      visible();
      await tester.tap(_key('system'));
      await tester.pumpAndSettle();
      for (final inset in [316.0, 0.0, 316.0]) {
        if (inset == 0) {
          await tester.tap(
            find.bySemanticsIdentifier('vault.keyboard.dismiss'),
          );
        } else if (!tester.testTextInput.hasAnyClients) {
          await tester.tap(find.byType(VaultSecretTextField));
        }
        await announceKeyboardFrame(
          tester,
          startInset: tester.view.viewInsets.bottom,
          endInset: inset,
        );
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pumpAndSettle();
        visible();
      }
    },
  );

  testWidgets('the system keyboard arrives after the Vault keyboard leaves', (
    tester,
  ) async {
    await mount(tester);
    await tester.pumpAndSettle();
    await tester.tap(_key('system'));
    await tester.pump();
    await tester.pump(_frame * 4);
    expect(_keyboard, findsOneWidget);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    await tester.pumpAndSettle();
    expect(_keyboard, findsNothing);
    expect(tester.testTextInput.hasAnyClients, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Reduce Motion and concealment leave no keyboard travel', (
    tester,
  ) async {
    final (_, controller) = await mount(tester, reduced: true);
    final open = tester.getTopLeft(_keyboard).dy;
    expect(open, closeTo(778 - VaultKeyboard.height(375, 1), .01));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(_keyboard).dy, open);
    controller.setForeground(false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(_keyboard, findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    controller.setForeground(true);
    // The prompt, the keyboard it asks for, then its panel.
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(tester.getTopLeft(_keyboard).dy, open);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final exit in ['cancel', 'PIN']) {
    testWidgets('Reduce Motion drops the keyboard at once on $exit', (
      tester,
    ) async {
      final (_, controller) = await mount(tester, reduced: true);
      expect(_keyboard, findsOneWidget);
      unawaited(
        exit == 'PIN'
            ? controller.perform(CredentialAction.switchToPin)
            : controller.revoke(_operation),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pump();
      expect(_keyboard, findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('PIN digits settle only after a wrong PIN', (tester) async {
    final (native, controller) = await mount(
      tester,
      method: CredentialMethod.pin,
    );
    Finder pinKey(int i) => vaultControl('vault.credential.pin.key.$i');
    double alpha() => tester
        .widget<Opacity>(
          find.descendant(of: pinKey(1), matching: find.byType(Opacity)),
        )
        .opacity;
    await tester.pump(_frame * 3);
    expect(alpha(), 1, reason: 'first appearance');
    controller.setForeground(false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    controller.setForeground(true);
    await tester.pump();
    await tester.pump(_frame * 3);
    expect(alpha(), 1, reason: 'resume');
    native.onSubmit = (operation, _) async =>
        native.need(operation, feedback: CredentialFeedback.mismatch);
    await tester.pumpAndSettle();
    for (var i = 0; i < 6; i++) {
      await tester.tap(pinKey(i));
      await tester.pump();
    }
    await tester.pump(_frame * 3);
    expect(alpha(), lessThan(1), reason: 'wrong PIN');
    await tester.pumpAndSettle();
    expect(alpha(), 1);
    // The retained wrong-PIN feedback cannot replay the motion on resume.
    controller.setForeground(false);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    controller.setForeground(true);
    await tester.pump();
    await tester.pump(_frame * 3);
    expect(controller.frame!.feedback, CredentialFeedback.mismatch);
    expect(alpha(), 1, reason: 'resume after a wrong PIN');
    debugDefaultTargetPlatformOverride = null;
  });
}
