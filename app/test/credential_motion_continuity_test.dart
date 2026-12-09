import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_inset_motion.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/liquid_metal.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

const operation =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
Future<void> paint(WidgetTester tester) async {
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
  Future<(CredentialOperationActor, CredentialRouteController)> mount(
    WidgetTester tester,
    TargetPlatform platform, {
    CredentialMethod method = CredentialMethod.pin,
    CredentialFlow flow = CredentialFlow.unlock,
    CredentialPurpose purpose = CredentialPurpose.unlock,
    bool reduced = false,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 812)
      ..padding = const FakeViewPadding(top: 50, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    final actor = CredentialOperationActor();
    final controller = CredentialRouteController(
      actor,
      contextFor: (_) => CredentialContext(
        flow,
        signing: flow == CredentialFlow.signing
            ? const CredentialSigningHeader.request()
            : null,
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await actor.dispose();
      tester.view.reset();
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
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
        operation,
        flow,
        () async => actor.need(
          operation,
          method: method,
          purpose: purpose,
          feedback: CredentialFeedback.mismatch,
        ),
      ),
    );
    await paint(tester);
    return (actor, controller);
  }

  Future<void> inset(WidgetTester tester, double value) async {
    tester.view
      ..viewInsets = FakeViewPadding(bottom: value)
      ..padding = FakeViewPadding(top: 50, bottom: value == 0 ? 34 : 0);
    await paint(tester);
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} outgoing method copy is absent and shape exits by80ms without a blank frame',
      (tester) async {
        final (_, controller) = await mount(
          tester,
          platform,
          method: CredentialMethod.password,
        );
        await controller.perform(CredentialAction.switchToPin);
        await paint(tester);
        expect(find.text("Enter a vault's password"), findsNothing);
        double alpha(Finder child) => child.evaluate().isEmpty
            ? 0
            : tester
                  .widget<FadeTransition>(
                    find
                        .ancestor(
                          of: child,
                          matching: find.byType(FadeTransition),
                        )
                        .first,
                  )
                  .opacity
                  .value;
        final incoming = find.byType(VaultPinKeypad);
        final outgoing = find.byType(CredentialMethodShape);
        for (final elapsed in [0, 35, 35, 10]) {
          await tester.pump(Duration(milliseconds: elapsed));
          expect(alpha(incoming) + alpha(outgoing), greaterThan(.5));
        }
        expect(alpha(outgoing), closeTo(0, .0001));
        await tester.pump(const Duration(milliseconds: 80));
        await paint(tester);
        expect(outgoing, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
    for (final reduced in [false, true]) {
      testWidgets(
        '${platform.name} method crossfade keeps only an empty public outgoing shape, reduced=$reduced',
        (tester) async {
          final (actor, controller) = await mount(
            tester,
            platform,
            reduced: reduced,
          );
          tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(1);
          tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(2);
          await paint(tester);
          await controller.perform(CredentialAction.switchToPassword);
          await paint(tester);
          final field = find.byType(VaultSecretTextField);
          expect(field, findsOneWidget);
          expect(
            tester.widget<VaultSecretTextField>(field).controller.length,
            0,
          );
          if (reduced) {
            expect(find.byType(VaultPinKeypad), findsNothing);
          } else {
            expect(find.byType(VaultPinKeypad), findsOneWidget);
            expect(
              tester
                  .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                  .enabled,
              false,
            );
            expect(
              tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
              0,
            );
            // The outgoing shape is not an old input form or input owner.
            expect(
              find.ancestor(
                of: find.byType(VaultPinKeypad),
                matching: find.byType(CredentialRouteForm),
              ),
              findsNothing,
            );
            double alpha(Finder child) => child.evaluate().isEmpty
                ? 0
                : tester
                      .widget<FadeTransition>(
                        find
                            .ancestor(
                              of: child,
                              matching: find.byType(FadeTransition),
                            )
                            .first,
                      )
                      .opacity
                      .value;
            for (var frame = 0; frame < 3; frame++) {
              expect(
                alpha(field) + alpha(find.byType(VaultPinKeypad)),
                greaterThan(.5),
              );
              await tester.pump(const Duration(milliseconds: 35));
            }
            await controller.perform(CredentialAction.switchToPin);
            await paint(tester);
            expect(find.byType(VaultSecretTextField), findsNothing);
            expect(
              tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
              0,
            );
            // Paint once past the 140ms endpoint so completion removes the shape.
            await tester.pump(const Duration(milliseconds: 160));
            await paint(tester);
            expect(find.byType(VaultPinKeypad), findsOneWidget);
            expect(find.text('Password'), findsNothing);
            await controller.perform(CredentialAction.switchToPassword);
            await paint(tester);
            await tester.pump(const Duration(milliseconds: 35));
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                const FakeAccessibilityFeatures(disableAnimations: true);
            await paint(tester);
            expect(find.byType(CredentialMethodShape), findsNothing);
            expect(find.byType(VaultSecretTextField), findsOneWidget);
          }
          expect(actor.comparisons, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }
    for (final method in CredentialMethod.values) {
      testWidgets(
        '${platform.name} $method pending submission keeps only masked count, privacy clears it',
        (tester) async {
          final (actor, controller) = await mount(
            tester,
            platform,
            method: method,
          );
          final pending = Completer<CredentialStep>();
          actor.onSubmit = (_, _) => pending.future;
          if (method == CredentialMethod.pin) {
            final rect = tester.getRect(find.byType(VaultPinKeypad));
            for (var digit = 0; digit < 6; digit++) {
              tester
                  .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                  .onDigit(digit);
              await paint(tester);
            }
            expect(controller.phase, CredentialRoutePhase.checking);
            expect(
              tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
              6,
            );
            expect(tester.getRect(find.byType(VaultPinKeypad)), rect);
            expect(
              tester
                  .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                  .enabled,
              false,
            );
            controller.clearForPrivacy();
            await paint(tester);
            expect(
              tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
              0,
            );
          } else {
            final field = find.byType(VaultSecretTextField);
            await tester.tap(field);
            await paint(tester);
            tester.testTextInput.enterText('Public9!');
            final input = tester.widget<VaultSecretTextField>(field).controller;
            await tester.tap(find.bySemanticsLabel('Show password'));
            await paint(tester);
            await tester.testTextInput.receiveAction(TextInputAction.done);
            await paint(tester);
            expect(input.length, 0);
            expect(find.byType(VaultSecretTextField), findsNothing);
            expect(find.text('Public9!'), findsNothing);
            expect(find.text('••••••••'), findsOneWidget);
            final submit = tester.widget<VaultButton>(find.byType(VaultButton));
            expect(submit.label, 'Unlocking…');
            expect(submit.onPressed, isNull);
            controller.clearForPrivacy();
            await paint(tester);
            expect(find.text('••••••••'), findsNothing);
          }
          controller.restoreAfterPrivacy();
          pending.complete(
            actor.need(
              operation,
              method: method,
              feedback: CredentialFeedback.mismatch,
            ),
          );
          await paint(tester);
          if (method == CredentialMethod.pin) {
            expect(
              tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
              0,
            );
          } else {
            expect(
              tester
                  .widget<VaultSecretTextField>(
                    find.byType(VaultSecretTextField),
                  )
                  .controller
                  .length,
              0,
            );
          }
          expect(actor.comparisons, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }
    for (final reduced in [false, true]) {
      testWidgets(
        '${platform.name} method round trips retain mark and title; retire input, reduced=$reduced',
        (tester) async {
          final (actor, controller) = await mount(
            tester,
            platform,
            reduced: reduced,
          );
          await tester.pump(const Duration(milliseconds: 320));
          final mark = tester.element(find.byType(VaultLogoMetal));
          final shader = tester.element(find.byType(LiquidMetal));
          final title = tester.element(find.byType(CredentialTitle));
          final markRect = tester.getRect(find.byType(VaultLogoMetal));
          final titleRect = tester.getRect(find.byType(CredentialTitle));
          await controller.perform(CredentialAction.switchToPassword);
          await paint(tester);
          expect(tester.element(find.byType(VaultLogoMetal)), same(mark));
          expect(tester.element(find.byType(CredentialTitle)), same(title));
          expect(tester.getRect(find.byType(VaultLogoMetal)), markRect);
          expect(tester.getRect(find.byType(CredentialTitle)), titleRect);
          expect(tester.element(find.byType(LiquidMetal)), same(shader));
          final fades = find.ancestor(
            of: find.byType(VaultSecretTextField),
            matching: find.byType(FadeTransition),
          );
          if (reduced) {
            expect(
              fades.evaluate().every(
                (element) =>
                    (element.widget as FadeTransition).opacity.value == 1,
              ),
              true,
            );
          } else {
            expect(tester.widget<FadeTransition>(fades.first).opacity.value, 0);
            await tester.pump(const Duration(milliseconds: 70));
            expect(
              tester.widget<FadeTransition>(fades.first).opacity.value,
              inExclusiveRange(0, 1),
            );
            await tester.pump(const Duration(milliseconds: 70));
            expect(tester.widget<FadeTransition>(fades.first).opacity.value, 1);
          }
          final field = find.byType(VaultSecretTextField);
          await tester.tap(field);
          await paint(tester);
          tester.testTextInput.enterText('Public9!');
          final input = tester.widget<VaultSecretTextField>(field).controller;
          expect(input.length, 8);
          await controller.perform(CredentialAction.switchToPin);
          expect(
            input.length,
            0,
          ); // synchronous retirement before the next paint
          await paint(tester);
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(tester.element(find.byType(VaultLogoMetal)), same(mark));
          expect(tester.element(find.byType(CredentialTitle)), same(title));
          expect(tester.getRect(find.byType(VaultLogoMetal)), markRect);
          expect(tester.getRect(find.byType(CredentialTitle)), titleRect);
          expect(
            tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
            0,
          );
          await controller.perform(CredentialAction.switchToPassword);
          await paint(tester);
          expect(
            tester.widget<VaultSecretTextField>(field).controller.length,
            0,
          );
          expect(find.textContaining('didn’t open a vault'), findsNothing);
          expect(actor.comparisons, 0);
          expect(actor.issued, 1);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '${platform.name} Passwords-row endpoint update starts from published progress',
      (tester) async {
        await mount(tester, platform, method: CredentialMethod.password);
        double progress() => tester
            .widget<KeyboardInsetScope>(find.byType(KeyboardInsetScope))
            .progress;
        await announceKeyboardFrame(tester, startInset: 0, endInset: 317);
        await inset(tester, 79.25);
        expect(progress(), .25);
        await announceKeyboardFrame(tester, startInset: 317, endInset: 344);
        await paint(tester);
        expect(progress(), .25);
        await inset(tester, 172);
        expect(progress(), inExclusiveRange(.25, 1));
        await inset(tester, 344);
        expect(progress(), 1);
      },
    );

    testWidgets(
      '${platform.name} stationary frame during show/hide/reversal follows current engine inset',
      (tester) async {
        await mount(tester, platform, method: CredentialMethod.password);
        double progress() => tester
            .widget<KeyboardInsetScope>(find.byType(KeyboardInsetScope))
            .progress;
        await announceKeyboardFrame(tester, startInset: 0, endInset: 344);
        await inset(tester, 86);
        expect(progress(), closeTo(.25, .001));
        await announceKeyboardFrame(tester, startInset: 344, endInset: 344);
        await paint(tester);
        expect(progress(), closeTo(.25, .001));
        await inset(tester, 172);
        expect(progress(), closeTo(.5, .001));
        await announceKeyboardFrame(tester, startInset: 344, endInset: 0);
        await paint(tester);
        expect(progress(), closeTo(.5, .001));
        await inset(tester, 86);
        expect(progress(), closeTo(.25, .001));
        await announceKeyboardFrame(tester, startInset: 0, endInset: 0);
        await paint(tester);
        expect(progress(), closeTo(.25, .001));
        await inset(tester, 0);
        expect(progress(), 0);
      },
    );

    for (final (flow, purpose) in [
      (CredentialFlow.unlock, CredentialPurpose.unlock),
      (CredentialFlow.change, CredentialPurpose.current),
      (CredentialFlow.removal, CredentialPurpose.delete),
      (CredentialFlow.account, CredentialPurpose.authorize),
      (CredentialFlow.phrase, CredentialPurpose.authorize),
      (CredentialFlow.signing, CredentialPurpose.authorize),
    ]) {
      testWidgets(
        '${platform.name} $flow password mark uses bounded fit compression without clipping at 375x812',
        (tester) async {
          await mount(
            tester,
            platform,
            method: CredentialMethod.password,
            flow: flow,
            purpose: purpose,
          );
          await announceKeyboardFrame(tester, startInset: 0, endInset: 344);
          Rect? previous;
          for (final t in [0.0, .25, .5, .75, 1.0, .75, .5, .25, 0.0]) {
            if (t == .75 && tester.view.viewInsets.bottom == 344) {
              await announceKeyboardFrame(tester, startInset: 344, endInset: 0);
            }
            await inset(tester, 344 * t);
            final mark = tester.getRect(find.byType(VaultLogoMetal));
            expect(mark.width, inInclusiveRange(36.0, 56.0));
            expect(mark.top, greaterThanOrEqualTo(50));
            expect(
              mark.bottom,
              lessThan(tester.getRect(find.byType(VaultSecretTextField)).top),
            );
            expect(
              tester.getSize(find.byType(VaultSecretTextField)).height,
              76,
            );
            if (previous != null) {
              expect((mark.top - previous.top).abs(), lessThanOrEqualTo(14));
            }
            previous = mark;
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
