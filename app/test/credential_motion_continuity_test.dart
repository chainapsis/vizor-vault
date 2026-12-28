import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_inset_motion.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/liquid_metal.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';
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
    bool builtIn = false,
    Size size = const Size(375, 812),
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = const FakeViewPadding(top: 50, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    final actor = CredentialOperationActor();
    final preference = VaultKeyboardPreference();
    if (builtIn) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (_) async => {'version': 1, 'enabled': true},
      );
      await preference.load();
    }
    final controller = CredentialRouteController(
      actor,
      vaultKeyboard: builtIn ? () => preference : null,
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
      preference.dispose();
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

  double opacity(WidgetTester tester, Finder control) => tester
      .widgetList<FadeTransition>(
        find.ancestor(of: control, matching: find.byType(FadeTransition)),
      )
      .fold(1.0, (value, fade) => value * fade.opacity.value);

  final ghost = find.byKey(const ValueKey('credential-method-ghost'));

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final builtIn in [false, true]) {
      testWidgets(
        '${platform.name} method switch tracks one keyboard without rebuilding controls, builtIn=$builtIn',
        (tester) async {
          final (_, controller) = await mount(
            tester,
            platform,
            builtIn: builtIn,
            size: const Size(375, 760),
          );
          await tester.pumpAndSettle();
          final logo = find.byType(VaultLogoMetal);
          final title = find.byType(CredentialTitle);
          final field = find.byType(VaultSecretTextField);
          final pad = find.byType(VaultPinKeypad);
          final rest = tester.getRect(logo);
          double gap() =>
              tester.getTopLeft(title).dy - tester.getBottomLeft(logo).dy;
          final restGap = gap();
          final startSwitch = tester.getCenter(find.text('Use a password'));
          await tester.tap(find.text('Use a password'));
          await paint(tester);
          expect(
            tester.getCenter(find.text('Use a 6-digit PIN')),
            startSwitch + const Offset(36, 0),
          );
          expect(tester.getRect(logo), rest);
          expect(opacity(tester, field), 0);
          if (!builtIn) {
            await announceKeyboardFrame(tester, startInset: 0, endInset: 310);
            await tester.pump();
          }
          final builds = <Type, int>{};
          debugOnRebuildDirtyWidget = (element, _) {
            final type = element.widget.runtimeType;
            if (const {
              VaultPinKeypad,
              VaultPinKeypadGhost,
              VaultRetiredSecretField,
              VaultPinDots,
              VaultSecretTextField,
              VaultButton,
              VaultKeyboard,
              CredentialRouteForm,
            }.contains(type)) {
              builds.update(type, (n) => n + 1, ifAbsent: () => 1);
            }
          };
          addTearDown(() => debugOnRebuildDirtyWidget = null);
          Future<void> advance(double bottom) async {
            if (!builtIn) {
              tester.view.viewInsets = FakeViewPadding(bottom: bottom);
            }
            await tester.pump(const Duration(milliseconds: 48));
          }

          await advance(80);
          final middle = tester.getRect(logo);
          final middleGap = gap();
          expect(opacity(tester, field), inExclusiveRange(0, 1));
          await advance(180);
          await advance(310);
          await tester.pumpAndSettle();
          final open = tester.getRect(logo);
          expect(middle.top, inExclusiveRange(open.top, rest.top));
          expect(middle.width, inExclusiveRange(open.width, rest.width));
          expect(middleGap, inExclusiveRange(gap(), restGap));
          expect(builds, isEmpty);
          expect(tester.binding.hasScheduledFrame, isFalse);

          final retired = tester.widget<VaultSecretTextField>(field).controller;
          expect(retired.editPassword(65), isTrue);
          await controller.perform(CredentialAction.switchToPin);
          expect(retired.isEmpty, isTrue);
          expect(retired.editPassword(65), isFalse);
          await paint(tester);
          expect(field, findsNothing);
          expect(tester.getRect(logo), open);
          expect(opacity(tester, pad), 0);
          final keypad = tester.getRect(pad);
          final switcher = tester.getRect(find.text('Use a password'));
          if (!builtIn) {
            await announceKeyboardFrame(tester, startInset: 310, endInset: 0);
            await tester.pump();
          }
          builds.clear();
          await advance(230);
          expect(
            tester.getRect(logo).top,
            inExclusiveRange(open.top, rest.top),
          );
          expect(opacity(tester, pad), inExclusiveRange(0, 1));
          await advance(110);
          await advance(0);
          await tester.pumpAndSettle();
          expect(tester.getRect(logo), rest);
          expect(tester.getRect(pad), keypad.shift(const Offset(0, -32)));
          expect(
            tester.getRect(find.text('Use a password')),
            switcher.shift(const Offset(36, 0)),
          );
          expect(builds, isEmpty);
          expect(tester.binding.hasScheduledFrame, isFalse);
        },
      );

      testWidgets(
        '${platform.name} reduced method switches replace controls immediately, builtIn=$builtIn',
        (tester) async {
          final (_, controller) = await mount(
            tester,
            platform,
            builtIn: builtIn,
            reduced: true,
          );
          await tester.pumpAndSettle();
          for (final (action, type) in [
            (CredentialAction.switchToPassword, VaultSecretTextField),
            (CredentialAction.switchToPin, VaultPinKeypad),
          ]) {
            await controller.perform(action);
            await tester.pump();
            expect(opacity(tester, find.byType(type)), 1);
            expect(ghost, findsNothing);
            expect(
              tester
                  .widget<CredentialRouteForm>(find.byType(CredentialRouteForm))
                  .methodOrigin,
              isNull,
            );
            await paint(tester);
            final end = tester.getRect(find.byType(type));
            await tester.pump(const Duration(milliseconds: 64));
            expect(tester.getRect(find.byType(type)), end);
            expect(tester.binding.hasScheduledFrame, isFalse);
          }
        },
      );

      testWidgets(
        '${platform.name} privacy restoration never replays a method switch, builtIn=$builtIn',
        (tester) async {
          final (_, controller) = await mount(
            tester,
            platform,
            builtIn: builtIn,
          );
          await tester.pumpAndSettle();
          await controller.perform(CredentialAction.switchToPassword);
          controller.clearForPrivacy();
          controller.restoreAfterPrivacy();
          await paint(tester);
          expect(opacity(tester, find.byType(VaultSecretTextField)), 1);
          expect(
            tester
                .widget<CredentialRouteForm>(find.byType(CredentialRouteForm))
                .methodOrigin,
            isNull,
          );
        },
      );
    }

    testWidgets(
      '${platform.name} reversing a moving Vault keyboard keeps the current heading and starts fresh',
      (tester) async {
        final (_, controller) = await mount(tester, platform, builtIn: true);
        await tester.pumpAndSettle();
        final mark = find.byType(VaultLogoMetal);
        final dots = find.byType(VaultPinDots);
        await controller.perform(CredentialAction.switchToPassword);
        await paint(tester);
        await tester.pump(const Duration(milliseconds: 64));
        final first = tester.getRect(mark);
        await controller.perform(CredentialAction.switchToPin);
        await paint(tester);
        expect(tester.getRect(mark), first);
        expect(opacity(tester, dots), 0);
        final digit = tester
            .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
            .onDigit;
        digit(1);
        await tester.pump(const Duration(milliseconds: 32));
        expect(opacity(tester, dots), 1);
        expect(tester.widget<VaultPinDots>(dots).length, 1);
        final second = tester.getRect(mark);
        await controller.perform(CredentialAction.switchToPassword);
        // A stale keypad callback cannot write to the retired buffer.
        for (var i = 0; i < 5; i++) {
          digit(2);
        }
        await paint(tester);
        expect(tester.getRect(mark).top, closeTo(second.top, .01));
        expect(tester.getRect(mark).width, closeTo(second.width, .01));
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);
        await controller.perform(CredentialAction.switchToPin);
        await tester.pump();
        expect(tester.widget<VaultPinDots>(dots).length, 0);
      },
    );

    testWidgets('${platform.name} first keypad tap lands during the slide', (
      tester,
    ) async {
      final (_, controller) = await mount(
        tester,
        platform,
        method: CredentialMethod.password,
      );
      await tester.pumpAndSettle();
      await controller.perform(CredentialAction.switchToPin);
      await paint(tester);
      expect(ghost, findsOneWidget);
      final tap = await tester.startGesture(tester.getCenter(find.text('1')));
      await tester.pump();
      expect(ghost, findsNothing);
      expect(opacity(tester, find.byType(VaultPinKeypad)), 1);
      await tap.up();
      await tester.pumpAndSettle();
      expect(tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length, 1);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets(
      '${platform.name} Vault keyboard rises and settles the form on touch',
      (tester) async {
        final (_, controller) = await mount(tester, platform, builtIn: true);
        await tester.pumpAndSettle();
        await controller.perform(CredentialAction.switchToPassword);
        await paint(tester);
        final keyboard = find.byType(VaultKeyboard);
        final first = tester.getTopLeft(keyboard).dy;
        await tester.pump(const Duration(milliseconds: 96));
        final middle = tester.getTopLeft(keyboard).dy;
        expect(ghost, findsOneWidget);
        final tap = await tester.startGesture(Offset(140, middle + 72));
        await tester.pump();
        expect(ghost, findsNothing);
        expect(opacity(tester, find.byType(VaultSecretTextField)), 1);
        await tap.cancel();
        await tester.pumpAndSettle();
        expect(middle, inExclusiveRange(tester.getTopLeft(keyboard).dy, first));
        expect(tester.binding.hasScheduledFrame, isFalse);
      },
    );

    for (final interruption in [
      'tap',
      'edit',
      'reduce',
      'privacy',
      'revoke',
      'dispose',
    ]) {
      testWidgets(
        '${platform.name} $interruption settles a live method transition',
        (tester) async {
          final (_, controller) = await mount(tester, platform);
          await tester.pumpAndSettle();
          await controller.perform(CredentialAction.switchToPassword);
          await paint(tester);
          await tester.pump(const Duration(milliseconds: 48));
          final field = find.byType(VaultSecretTextField);
          expect(ghost, findsOneWidget);
          expect(opacity(tester, field), inExclusiveRange(0, 1));
          switch (interruption) {
            case 'tap':
              await tester.tap(field);
            case 'edit':
              tester.testTextInput.enterText('a');
            case 'reduce':
              tester.platformDispatcher.accessibilityFeaturesTestValue =
                  const FakeAccessibilityFeatures(disableAnimations: true);
            case 'privacy':
              controller.clearForPrivacy();
            case 'revoke':
              await controller.revoke(operation);
            case 'dispose':
              await tester.pumpWidget(const SizedBox.shrink());
          }
          await tester.pump();
          expect(ghost, findsNothing);
          if (field.evaluate().isNotEmpty) {
            expect(opacity(tester, field), 1);
            if (interruption == 'edit') {
              expect(
                tester.widget<VaultSecretTextField>(field).controller.length,
                1,
              );
            }
          }
          await tester.pumpAndSettle();
          expect(tester.binding.hasScheduledFrame, isFalse);
          expect(tester.takeException(), isNull);
        },
      );
    }

    for (final reduced in [false, true]) {
      for (final method in CredentialMethod.values) {
        testWidgets(
          '${platform.name} $method retires input before the entrance, reduced=$reduced',
          (tester) async {
            final (actor, controller) = await mount(
              tester,
              platform,
              method: method,
              reduced: reduced,
            );
            await tester.pump(const Duration(milliseconds: 400));
            final fromPassword = method == CredentialMethod.password;
            VaultPasswordController? retiredPassword;
            if (fromPassword) {
              final field = find.byType(VaultSecretTextField);
              await tester.tap(field);
              await paint(tester);
              tester.testTextInput.enterText('Public9!');
              retiredPassword = tester
                  .widget<VaultSecretTextField>(field)
                  .controller;
            } else {
              tester
                  .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                  .onDigit(1);
              tester
                  .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                  .onDigit(2);
            }
            await paint(tester);
            final oldInput = tester.getRect(
              find.byType(fromPassword ? VaultSecretTextField : VaultPinDots),
            );
            final oldPad = fromPassword
                ? null
                : tester.getRect(find.byType(VaultPinKeypad));
            final oldForm = tester.element(find.byType(CredentialRouteForm));
            final oldIdentity = controller.frame!.identity;
            await controller.perform(
              fromPassword
                  ? CredentialAction.switchToPin
                  : CredentialAction.switchToPassword,
            );
            expect(retiredPassword?.length ?? 0, 0);
            expect(retiredPassword?.editPassword(65) ?? false, isFalse);
            expect(controller.frame!.identity, isNot(same(oldIdentity)));
            await paint(tester);
            expect(oldForm.mounted, isFalse);
            expect(find.byType(CredentialRouteForm), findsOneWidget);
            final input = fromPassword
                ? find.byType(VaultPinKeypad)
                : find.byType(VaultSecretTextField);
            expect(input, findsOneWidget);
            expect(
              fromPassword
                  ? find.byType(VaultSecretTextField)
                  : find.byType(VaultPinKeypad),
              findsNothing,
            );
            if (fromPassword) {
              expect(
                tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
                0,
              );
            } else {
              expect(
                tester.widget<VaultSecretTextField>(input).controller.length,
                0,
              );
            }
            final moving = fromPassword ? find.byType(VaultPinDots) : input;
            final outgoing = find.descendant(
              of: ghost,
              matching: find.byType(
                fromPassword ? VaultRetiredSecretField : VaultPinDots,
              ),
            );
            final padGhost = find.byType(VaultPinKeypadGhost);
            final direction = fromPassword ? -1.0 : 1.0;
            final start = tester.getCenter(moving);
            final padStart = fromPassword ? tester.getCenter(input) : null;
            expect(ghost, reduced ? findsNothing : findsOneWidget);
            if (!reduced) {
              expect(tester.widget<IgnorePointer>(ghost).ignoring, isTrue);
              expect(
                find.descendant(
                  of: ghost,
                  matching: find.byType(ExcludeSemantics),
                ),
                findsWidgets,
              );
              expect(
                find.descendant(of: ghost, matching: find.byType(EditableText)),
                findsNothing,
              );
              expect(outgoing.hitTestable(), findsNothing);
              expect(tester.getRect(outgoing), oldInput);
              expect(opacity(tester, outgoing), 1);
              if (fromPassword) {
                expect(
                  tester
                      .widget<VaultRetiredSecretField>(outgoing)
                      .obscuredLength,
                  0,
                );
                expect(find.textContaining('Public9!'), findsNothing);
              } else {
                expect(tester.widget<VaultPinDots>(outgoing).length, 0);
                expect(tester.getRect(padGhost), oldPad);
                expect(padGhost.hitTestable(), findsNothing);
              }
            }
            expect(opacity(tester, moving), reduced ? 1 : 0);
            await tester.pump(const Duration(milliseconds: 64));
            final middle = tester.getCenter(moving);
            if (!reduced) {
              const t = 64 / 272;
              final enter = const Interval(
                .12,
                1,
                curve: Curves.easeOutCubic,
              ).transform(t);
              final exit = const Interval(
                0,
                .45,
                curve: Curves.easeIn,
              ).transform(t);
              expect(opacity(tester, outgoing), closeTo(1 - exit, .001));
              expect(
                tester.getCenter(outgoing).dx,
                closeTo(oldInput.center.dx - direction * 36 * exit, .01),
              );
              expect(opacity(tester, moving), closeTo(enter, .001));
              expect(
                middle.dx,
                closeTo(start.dx - direction * 36 * enter, .01),
              );
              if (fromPassword) {
                final rise = Curves.easeOutCubic.transform(t);
                expect(opacity(tester, input), closeTo(rise, .001));
                expect(
                  tester.getCenter(input).dy,
                  closeTo(padStart!.dy - 32 * rise, .01),
                );
              } else {
                final drop = const Interval(
                  0,
                  .55,
                  curve: Curves.easeIn,
                ).transform(t);
                expect(opacity(tester, padGhost), closeTo(1 - drop, .001));
                expect(
                  tester.getCenter(padGhost).dy,
                  closeTo(oldPad!.center.dy + 32 * drop, .01),
                );
              }
            }
            await tester.pump(const Duration(milliseconds: 96));
            expect(ghost, findsNothing);
            await tester.pump(const Duration(milliseconds: 120));
            expect(opacity(tester, moving), 1);
            expect(opacity(tester, input), 1);
            final end = tester.getCenter(moving);
            expect(
              start.dx - end.dx,
              closeTo(reduced ? 0 : direction * 36, .01),
            );
            expect(start.dy, closeTo(end.dy, .01));
            expect(tester.binding.hasScheduledFrame, isFalse);
            expect(actor.comparisons, 0);
            expect(tester.takeException(), isNull);
          },
        );
      }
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
          expect(
            opacity(tester, find.byType(VaultSecretTextField)),
            reduced ? 1 : 0,
          );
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
