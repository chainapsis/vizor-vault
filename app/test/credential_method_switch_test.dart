import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/pressable.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

const _operation =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
CredentialAction _other(CredentialMethod method) =>
    method == CredentialMethod.pin
    ? CredentialAction.switchToPassword
    : CredentialAction.switchToPin;

// Public synthetic payloads only. No stored credential or durable attempt state.
SecretPayload _payload(CredentialMethod method) =>
    method == CredentialMethod.pin
    ? SecretPayload.pin(Uint8List.fromList([48, 49, 50, 51, 52, 53]))
    : SecretPayload.password(Uint8List.fromList('Public9!'.codeUnits));

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final method in CredentialMethod.values) {
    for (final feedback in [
      CredentialFeedback.mismatch,
      CredentialFeedback.confirmationMismatch,
      CredentialFeedback.duplicate,
      CredentialFeedback.biometricCancelled,
    ]) {
      test(
        'switch clears $feedback from $method across return and resume',
        () async {
          final actor = CredentialOperationActor();
          final controller = CredentialRouteController(actor);
          addTearDown(actor.dispose);
          addTearDown(controller.dispose);
          final terminal = controller.run(
            _operation,
            CredentialFlow.unlock,
            () async =>
                actor.need(_operation, method: method, feedback: feedback),
          );
          await Future<void>.delayed(Duration.zero);
          var retired = 0;
          controller.registerInputRetirement(
            controller.frame!.identity,
            () => retired++,
          );
          await controller.perform(_other(method));
          expect(controller.frame!.feedback, CredentialFeedback.none);
          expect(retired, 1);
          await controller.perform(_other(controller.frame!.method));
          expect(controller.frame!.method, method);
          expect(controller.frame!.feedback, CredentialFeedback.none);
          controller.setForeground(false);
          controller.setForeground(true);
          expect(controller.frame!.feedback, CredentialFeedback.none);
          controller.clearForPrivacy();
          controller.restoreAfterPrivacy();
          expect(controller.frame!.feedback, CredentialFeedback.none);
          expect(actor.issued, 1);
          expect(actor.comparisons, 0);
          actor.onSubmit = (operation, _) async => actor.need(
            operation,
            method: method,
            feedback: CredentialFeedback.mismatch,
          );
          await controller.submit(_payload(method));
          expect(actor.comparisons, 1);
          expect(controller.frame!.feedback, CredentialFeedback.mismatch);
          await controller.revoke(_operation);
          await terminal;
        },
      );
    }
    test('switch cannot bypass shared delay from $method', () async {
      var now = Duration.zero;
      final actor = CredentialOperationActor();
      final controller = CredentialRouteController(actor, now: () => now);
      addTearDown(actor.dispose);
      addTearDown(controller.dispose);
      actor.onSubmit = (operation, _) async => actor.need(
        operation,
        method: method,
        feedback: CredentialFeedback.delayed,
        delay: 60000,
      );
      final terminal = controller.run(
        _operation,
        CredentialFlow.unlock,
        () async => actor.need(_operation, method: method),
      );
      await Future<void>.delayed(Duration.zero);
      await controller.submit(_payload(method));
      expect(actor.comparisons, 1);
      expect(controller.canPerform(_other(method)), isFalse);
      await controller.perform(_other(method));
      expect(controller.frame!.method, method);
      expect(controller.frame!.feedback, CredentialFeedback.delayed);
      expect(controller.frame!.remainingMs, 60000);
      now = const Duration(seconds: 30);
      controller.setForeground(false);
      controller.setForeground(true);
      expect(controller.frame!.remainingMs, 30000);
      expect(controller.inputEnabled, isFalse);
      await controller.submit(_payload(method));
      expect(actor.comparisons, 1);
      now = const Duration(seconds: 60);
      await controller.perform(_other(method));
      expect(controller.frame!.remainingMs, 0);
      expect(actor.comparisons, 1);
      expect(actor.issued, 2);
      await controller.revoke(_operation);
      await terminal;
    });
  }

  Future<(CredentialOperationActor, CredentialRouteController)> mount(
    WidgetTester tester,
    TargetPlatform platform, {
    CredentialMethod method = CredentialMethod.pin,
    CredentialFlow flow = CredentialFlow.unlock,
    CredentialPurpose purpose = CredentialPurpose.unlock,
    CredentialFeedback feedback = CredentialFeedback.none,
    Size size = const Size(375, 812),
    double scale = 1,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = const FakeViewPadding(top: 47, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    final actor = CredentialOperationActor();
    final controller = CredentialRouteController(
      actor,
      contextFor: (_) => CredentialContext(flow),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await actor.dispose();
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
      debugDefaultTargetPlatformOverride = null;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        builder: (_, child) => VaultKeyboardToolbar(
          child: CredentialRoutePresenter(
            credentials: controller,
            child: child!,
          ),
        ),
        home: const Scaffold(),
      ),
    );
    unawaited(
      controller.run(
        _operation,
        flow,
        () async => actor.need(
          _operation,
          method: method,
          purpose: purpose,
          feedback: feedback,
        ),
      ),
    );
    await _paint(tester);
    return (actor, controller);
  }

  Future<void> inset(WidgetTester tester, double value) async {
    tester.view
      ..viewInsets = FakeViewPadding(bottom: value)
      ..padding = FakeViewPadding(top: 47, bottom: value == 0 ? 34 : 0);
    await _paint(tester);
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} split password keeps focus and actions through a PIN round trip',
      (tester) async {
        tester.view.displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
        final (actor, controller) = await mount(
          tester,
          platform,
          size: const Size(864, 800),
        );
        await tester.pumpAndSettle();
        final keypad = find.byType(VaultPinKeypad);
        final start = tester.getRect(keypad);
        await tester.tap(find.text('Use a password'));
        await _paint(tester);
        await tester.pumpAndSettle();
        expect(controller.frame!.method, CredentialMethod.password);
        final field = find.byType(VaultSecretTextField);
        final submit = find.byType(VaultButton);
        final switcher = find.text('Use a 6-digit PIN');
        final focus = tester.widget<VaultSecretTextField>(field).focusNode!;
        expect(focus.hasFocus, isTrue);
        expect(tester.widget<VaultButton>(submit).onPressed, isNull);
        final scroll = Scrollable.of(tester.element(field)).position;
        expect(scroll.pixels, 0);
        await announceKeyboardFrame(tester, startInset: 0, endInset: 400);
        for (final bottom in [0.0, 200.0, 400.0]) {
          await inset(tester, bottom);
          await tester.pumpAndSettle();
          for (final control in [field, submit, switcher]) {
            final rect = tester.getRect(control);
            expect(rect.left, greaterThanOrEqualTo(0));
            expect(rect.right, lessThanOrEqualTo(420));
            expect(rect.bottom, lessThanOrEqualTo(800 - bottom));
          }
          expect(focus.hasFocus, isTrue);
        }
        expect(
          tester.getRect(field).bottom,
          lessThanOrEqualTo(tester.getRect(submit).top),
        );
        expect(scroll.pixels, greaterThan(0));
        expect(field.hitTestable(), findsOneWidget);
        tester.testTextInput.enterText('PublicFixture1!');
        await tester.pumpAndSettle();
        expect(tester.widget<VaultButton>(submit).onPressed, isNotNull);
        expect(submit.hitTestable(), findsOneWidget);
        await tester.tap(switcher);
        await _paint(tester);
        await tester.pumpAndSettle();
        expect(controller.frame!.method, CredentialMethod.pin);
        expect(tester.getRect(keypad), start);
        await announceKeyboardFrame(tester, startInset: 400, endInset: 0);
        await inset(tester, 0);
        await tester.pumpAndSettle();
        expect(tester.getRect(keypad), start);
        expect(
          tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
          0,
        );
        expect(actor.comparisons, 0);
      },
    );

    for (final method in CredentialMethod.values) {
      testWidgets(
        '${platform.name} $method switch clears painted and spoken error',
        (tester) async {
          final semantics = tester.ensureSemantics();
          try {
            final (actor, controller) = await mount(
              tester,
              platform,
              method: method,
              feedback: CredentialFeedback.mismatch,
            );
            expect(find.textContaining('didn’t open a vault'), findsOneWidget);
            for (var i = 0; i < 2; i++) {
              await controller.perform(_other(controller.frame!.method));
              await _paint(tester);
              expect(find.textContaining('didn’t open a vault'), findsNothing);
              expect(
                find.bySemanticsLabel(RegExp('didn.t open a vault')),
                findsNothing,
              );
              if (controller.frame!.method == CredentialMethod.pin) {
                final dots = tester.widget<VaultPinDots>(
                  find.byType(VaultPinDots),
                );
                expect(dots.error, isFalse);
                expect(dots.length, 0);
              } else {
                expect(
                  tester
                      .widget<VaultSecretTextField>(
                        find.byType(VaultSecretTextField),
                      )
                      .error,
                  isFalse,
                );
              }
            }
            expect(actor.comparisons, 0);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        '${platform.name} unlock actions stay centered across keyboard progress at $scale',
        (tester) async {
          await mount(
            tester,
            platform,
            method: CredentialMethod.password,
            scale: scale,
          );
          await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
          for (final value in [0.0, 170.0, 340.0]) {
            await inset(tester, value);
            final action = find
                .ancestor(
                  of: find.text('Use a 6-digit PIN'),
                  matching: find.byType(Pressable),
                )
                .first;
            expect(tester.getCenter(action).dx, closeTo(187.5, .01));
            final button = find.byType(VaultButton);
            expect(tester.getCenter(button).dx, closeTo(187.5, .01));
            expect(tester.getSize(button).width, closeTo(327, .01));
            if (platform == TargetPlatform.iOS && value == 340) {
              final contents = find
                  .descendant(of: action, matching: find.byType(Row))
                  .first;
              final dismiss = Rect.fromLTWH(
                375 - 24 - 48,
                812 - value - 16 - 48,
                48,
                48,
              );
              expect(tester.getRect(contents).overlaps(dismiss), isFalse);
            }
            expect(tester.takeException(), isNull);
          }
        },
      );
      for (final flow in CredentialFlow.values) {
        final purpose = switch (flow) {
          CredentialFlow.unlock => CredentialPurpose.unlock,
          CredentialFlow.setupCreate ||
          CredentialFlow.setupRestore ||
          CredentialFlow.change => CredentialPurpose.set,
          CredentialFlow.removal => CredentialPurpose.delete,
          _ => CredentialPurpose.authorize,
        };
        testWidgets(
          '${platform.name} $flow PIN geometry ignores closing keyboard at $scale',
          (tester) async {
            await mount(
              tester,
              platform,
              flow: flow,
              purpose: purpose,
              size: scale == 1 ? const Size(375, 812) : const Size(320, 693),
              scale: scale,
            );
            await announceKeyboardFrame(tester, startInset: 340, endInset: 0);
            Rect? key, pad;
            for (final value in [340.0, 300.0, 255.0, 170.0, 85.0, 0.0]) {
              await inset(tester, value);
              final button = find.byWidgetPredicate(
                (widget) =>
                    widget is Semantics &&
                    widget.properties.identifier ==
                        'vault.credential.pin.key.1',
              );
              final current = tester.getRect(button);
              final currentPad = tester.getRect(find.byType(VaultPinKeypad));
              if (value == 340) {
                key = current;
                pad = currentPad;
              }
              expect(
                current,
                key,
                reason: 'PIN keys use the final safe-area viewport from the first frame.',
              );
              expect(currentPad, pad);
              expect(current.width, inInclusiveRange(44, 76));
              expect(tester.takeException(), isNull);
            }
          },
        );
      }
    }
  }
}
