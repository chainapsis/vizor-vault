import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/motion/reveal.dart';
import 'package:vizor_vault/core/design/motion/credential_page_motion.dart';
import 'package:vizor_vault/core/design/motion/vault_motion.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/retired_secret_field.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';

const _capture = String.fromEnvironment('VAULT_TRANSITION_CAPTURE_DIR');
const _operation =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _oldColor = Color(0xff1f789c), _newColor = Color(0xff654c94);

double _alpha(WidgetTester tester, Finder finder) {
  var alpha = 1.0;
  tester.element(finder).visitAncestorElements((element) {
    if (element.widget case Opacity(opacity: final value)) {
      alpha *= value;
    }
    if (element.widget case FadeTransition(opacity: final value)) {
      alpha *= value.value;
    }
    return true;
  });
  return alpha;
}

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

class _Rig {
  final actor = CredentialOperationActor();
  late final controller = CredentialRouteController(
    actor,
    contextFor: (_) => context,
  );
  late final privacy = PrivacyCoverController(
    actor,
    clearInput: controller.clearForPrivacy,
  );
  final destination = ValueNotifier(('Settings', _oldColor));
  final boundary = GlobalKey();
  CredentialContext context = const CredentialContext(CredentialFlow.change);

  Future<void> mount(WidgetTester tester, {bool reduced = false}) async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..physicalSize = const Size(375, 812)
      ..devicePixelRatio = 1
      ..padding = const FakeViewPadding(top: 50, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    final privacy = this.privacy;
    const tuple = PrivacyCover(1, 1, PrivacyState.open);
    actor.covers.add(tuple);
    await privacy.acknowledgeFrame(tuple);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      privacy.dispose();
      destination.dispose();
      await actor.dispose();
      tester.view.reset();
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
        builder: (_, child) => ValueListenableBuilder(
          valueListenable: destination,
          builder: (_, value, _) => AppPrivacyHost(
            privacy: privacy,
            lockFailure: false,
            child: VaultKeyboardToolbar(
              child: RepaintBoundary(
                key: boundary,
                child: CredentialRoutePresenter(
                  credentials: controller,
                  destinationIdentity: value.$1,
                  child: child!,
                ),
              ),
            ),
          ),
        ),
        home: ValueListenableBuilder(
          valueListenable: destination,
          builder: (_, value, _) => VaultBodyReveal(
            identity: value.$1,
            child: Reveal(
              key: ValueKey(value.$1),
              offset: 0,
              child: Scaffold(
                backgroundColor: value.$2,
                body: Center(
                  child: Text(value.$1, key: const Key('destination')),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<CredentialResult> enter(
    CredentialFlow flow,
    CredentialMethod method, {
    bool hidden = false,
  }) {
    context = CredentialContext(
      flow,
      vault: CredentialVaultLabel(hidden ? 'Vault' : 'Public vault', 1),
      signing: flow == CredentialFlow.signing
          ? const CredentialSigningHeader.request()
          : null,
    );
    return controller.run(
      _operation,
      flow,
      () async => actor.need(
        _operation,
        method: method,
        purpose: flow == CredentialFlow.unlock
            ? CredentialPurpose.unlock
            : flow == CredentialFlow.change
            ? CredentialPurpose.current
            : CredentialPurpose.authorize,
      ),
    );
  }
}

Future<void> _frames(
  WidgetTester tester,
  _Rig rig, {
  required bool leaving,
  required CredentialMethod method,
  bool pixels = false,
  bool capture = false,
}) async {
  final images = <ui.Image>[];
  final observations = <Map<String, Object>>[];
  final initialShape = find.byKey(const ValueKey("credential-return-ground"));
  final startingAlpha = leaving && initialShape.evaluate().isNotEmpty
      ? _alpha(tester, initialShape)
      : 1.0;
  for (var ms = 0; ms <= 352; ms += 16) {
    if (ms > 0) await tester.pump(const Duration(milliseconds: 16));
    expect(
      _alpha(tester, find.byKey(const Key('destination'))),
      1,
      reason: 'The current destination must never fade, at $ms ms.',
    );
    final form = find.byType(CredentialRouteForm);
    final shape = find.byKey(const ValueKey("credential-return-ground"));
    final curtain = leaving ? shape : form;
    final alpha = curtain.evaluate().isEmpty ? 0.0 : _alpha(tester, curtain);
    if (ms == 64) {
      expect(
        alpha,
        leaving ? lessThan(startingAlpha * .8) : greaterThan(.2),
        reason: 'Content and ground must respond within the first four frames.',
      );
    }
    if (ms == 160) {
      final progress = Curves.easeOut.transform(160 / (leaving ? 220 : 200));
      expect(
        alpha,
        closeTo(leaving ? startingAlpha * (1 - progress) : progress, .02),
      );
    }
    if (leaving) {
      expect(form, findsNothing);
      expect(find.byType(VaultRetiredSecretField), findsNothing);
      expect(find.byType(VaultPinKeypad), findsNothing);
      expect(find.byType(VaultSecretTextField), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(
        find.bySemanticsIdentifier(RegExp(r'^vault\.credential\.pin\.')),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Password'), findsNothing);
      for (final dots in tester.widgetList<VaultPinDots>(
        find.byType(VaultPinDots),
      )) {
        expect(dots.length, 0);
      }
      for (final keypad in tester.widgetList<VaultPinKeypad>(
        find.byType(VaultPinKeypad),
      )) {
        expect(keypad.enabled, isFalse);
      }
    }
    if (pixels) {
      await tester.runAsync(() async {
        final render =
            rig.boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 1);
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        // Away from all controls: the complete opaque page must composite over
        // a fully painted destination, rather than an independently faded page.
        final context = tester.element(find.byType(CredentialRoutePresenter));
        final canvas = Theme.of(context).scaffoldBackgroundColor;
        final ground = rig.destination.value.$2;
        final expected = leaving
            ? Color.lerp(ground, canvas, alpha)!.toARGB32()
            : canvas.toARGB32();
        final index = (400 * image.width + 8) * 4;
        final rgb = [
          data.getUint8(index),
          data.getUint8(index + 1),
          data.getUint8(index + 2),
        ];
        for (var c = 0; c < 3; c++) {
          expect(
            rgb[c],
            closeTo((expected >> (16 - c * 8)) & 255, 2),
            reason: 'A blank or faded destination frame at $ms ms.',
          );
        }
        observations.add({
          'ms': ms,
          'curtainOpacity': alpha,
          'destinationOpacity': 1,
          'rgb': rgb,
        });
        if (capture && _capture.isNotEmpty) {
          final phase = leaving ? 'leave' : 'enter';
          final file = File('$_capture/$phase-$ms.png');
          await file.parent.create(recursive: true);
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          await file.writeAsBytes(png.buffer.asUint8List());
          images.add(image);
        } else {
          image.dispose();
        }
      });
    }
    expect(tester.takeException(), isNull);
  }
  if (images.isNotEmpty) {
    await tester.runAsync(() async {
      final phase = leaving ? 'leave' : 'enter';
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawColor(Colors.white, BlendMode.src);
      for (var i = 0; i < images.length; i++) {
        final x = (i % 5) * 150.0, y = (i ~/ 5) * 350.0;
        final label = TextPainter(
          textDirection: TextDirection.ltr,
          text: TextSpan(
            text: '${i * 16} ms',
            style: const TextStyle(
              color: Colors.black,
              fontSize: 16,
              fontFamily: 'Geist',
            ),
          ),
        )..layout();
        label.paint(canvas, Offset(x + 5, y + 3));
        label.dispose();
        canvas.drawImageRect(
          images[i],
          const Rect.fromLTWH(0, 0, 375, 812),
          Rect.fromLTWH(x, y + 24, 150, 324.8),
          Paint(),
        );
        images[i].dispose();
      }
      final picture = recorder.endRecording();
      final strip = await picture.toImage(750, 1050);
      picture.dispose();
      final png = (await strip.toByteData(format: ui.ImageByteFormat.png))!;
      await File('$_capture/$phase-strip.png')
          .writeAsBytes(png.buffer.asUint8List());
      strip.dispose();
      await File(
        '$_capture/$phase.json',
      ).writeAsString(const JsonEncoder.withIndent('  ').convert(observations));
    });
  }
}

void main() {
  test('credential motion matches native content entry and ground return', () {
    expect(CredentialPageMotion.duration, const Duration(milliseconds: 200));
    expect(
      CredentialPageMotion.returnDuration,
      const Duration(milliseconds: 220),
    );
    expect(CredentialPageMotion.curve, Curves.easeOut);
    expect(CredentialPageMotion.travel, 24);
  });
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final method in CredentialMethod.values) {
    for (final reduced in [false, true]) {
      testWidgets(
        '$method swipe keeps the live destination in sync, reduced=$reduced',
        (tester) async {
          final rig = _Rig();
          await rig.mount(tester, reduced: reduced);
          final running = rig.enter(CredentialFlow.signing, method);
          await _paint(tester);
          await tester.pumpAndSettle();
          final drain = Completer<CredentialStep>();
          rig.actor.onRevoke = (_) => drain.future;
          VaultPasswordController? password;
          if (method == CredentialMethod.pin) {
            tester
                .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                .onDigit(1);
          } else {
            password = tester
                .widget<VaultSecretTextField>(find.byType(VaultSecretTextField))
                .controller;
            tester.testTextInput.enterText('PublicFixture1!');
          }
          await tester.pump();
          final form = find.byType(CredentialRouteForm);
          final ground = find.byKey(const ValueKey('credential-return-ground'));
          final veil = find.byKey(const ValueKey('vault-back-veil'));
          final destination = find.byKey(const Key('destination'));
          final original = tester.getCenter(destination);
          final front = tester.getTopLeft(form);
          void check(double progress) {
            final depth = reduced || progress == 0 ? 0.0 : 1 - progress;
            expect(
              tester.getCenter(destination).dx,
              closeTo(original.dx - 375 * .30 * depth, .1),
            );
            expect(tester.getCenter(destination).dy, original.dy);
            expect(_alpha(tester, destination), 1);
            if (depth == 0) {
              expect(veil, findsNothing);
            } else {
              expect(
                tester.widget<ColoredBox>(veil).color.a,
                closeTo(.10 * depth, .001),
              );
            }
          }

          check(0);
          for (final commit in [false, true]) {
            final touch = await tester.startGesture(const Offset(2, 360));
            await touch.moveBy(const Offset(150, 0));
            await tester.pump();
            expect(tester.getTopLeft(form).dx, front.dx + (reduced ? 0 : 150));
            check(.4);
            if (!commit) {
              await touch.cancel();
              await tester.pumpAndSettle();
              check(0);
              expect(rig.actor.revokes, 0);
              if (password != null) expect(password.isEmpty, isFalse);
              continue;
            }
            await touch.up();
            await tester.pump();
          }

          expect(rig.actor.revokes, 1);
          if (password != null) expect(password.isEmpty, isTrue);
          expect(form, findsNothing);
          expect(find.byType(VaultSecretTextField), findsNothing);
          expect(find.byType(VaultPinKeypad), findsNothing);
          expect(tester.testTextInput.hasAnyClients, isFalse);
          if (reduced) {
            expect(ground, findsNothing);
            check(0);
          } else {
            check(.4);
            expect(tester.getTopLeft(ground).dx, closeTo(150, .1));
            rig.destination.value = ('Returned Settings', _newColor);
            await tester.pump(const Duration(milliseconds: 78));
            final progress = .4 + .6 * Curves.easeOutCubic.transform(.5);
            check(progress);
            expect(tester.getTopLeft(ground).dx, closeTo(375 * progress, .1));
          }
          drain.complete(CredentialDone(_operation, rig.actor.terminal));
          expect((await running).outcome, CredentialOutcome.cancelled);
          await tester.pumpAndSettle();
          expect(ground, findsNothing);
          check(0);
        },
      );
    }
    testWidgets(
      '$method paints every enter and leave frame over an unfaded destination',
      (tester) async {
        final rig = _Rig();
        await rig.mount(tester);
        final running = rig.enter(CredentialFlow.change, method);
        await _paint(tester);
        await _frames(
          tester,
          rig,
          leaving: false,
          method: method,
          pixels: true,
          capture: method == CredentialMethod.pin,
        );
        await rig.controller.perform(CredentialAction.cancel);
        await _paint(tester);
        await _frames(
          tester,
          rig,
          leaving: true,
          method: method,
          pixels: true,
          capture: method == CredentialMethod.pin,
        );
        expect((await running).outcome, CredentialOutcome.cancelled);
      },
    );
    for (final (flow, destination, hidden) in [
      (CredentialFlow.change, 'Unlock method', false),
      (CredentialFlow.account, 'Hidden vault account QR', true),
      (CredentialFlow.account, 'Connect / My address', false),
      (CredentialFlow.signing, 'Response QR', false),
    ]) {
      for (final success in [false, true]) {
        testWidgets(
          '$flow $destination $method returns with retired input, success=$success',
          (tester) async {
            final rig = _Rig();
            await rig.mount(tester);
            final running = rig.enter(flow, method, hidden: hidden);
            await _paint(tester);
            await _frames(tester, rig, leaving: false, method: method);
            VaultPasswordController? input;
            if (method == CredentialMethod.pin) {
              tester
                  .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                  .onDigit(1);
            } else {
              input = tester
                  .widget<VaultSecretTextField>(
                    find.byType(VaultSecretTextField),
                  )
                  .controller;
              tester.testTextInput.enterText('PublicFixture1!');
            }
            await tester.pump();
            if (success) {
              rig.actor.terminal = const CredentialResult(
                CredentialOutcome.completed,
                'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
                false,
                null,
              );
              if (method == CredentialMethod.pin) {
                for (var digit = 1; digit < 6; digit++) {
                  tester
                      .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                      .onDigit(digit);
                }
              } else {
                await tester.testTextInput.receiveAction(TextInputAction.done);
              }
            } else {
              unawaited(rig.controller.perform(CredentialAction.cancel));
            }
            final result = await running;
            expect(
              result.outcome,
              success
                  ? CredentialOutcome.completed
                  : CredentialOutcome.cancelled,
            );
            expect(input?.isEmpty ?? true, isTrue);
            rig.destination.value = (
              success ? destination : 'Settings',
              _newColor,
            );
            await _paint(tester);
            await _frames(tester, rig, leaving: true, method: method);
            expect(find.text('PublicFixture1!'), findsNothing);
          },
        );
      }
    }
  }

  for (final interruption in [
    'destination',
    'lock',
    'privacy',
    'background',
    'reduced',
  ]) {
    testWidgets(
      '$interruption interrupts the page without restoring a preceding destination',
      (tester) async {
        final rig = _Rig();
        await rig.mount(tester);
        final running = rig.enter(
          CredentialFlow.account,
          CredentialMethod.pin,
          hidden: true,
        );
        await _paint(tester);
        await tester.pump(const Duration(milliseconds: 224));
        await rig.controller.perform(CredentialAction.cancel);
        await running;
        await _paint(tester);
        await tester.pump(const Duration(milliseconds: 32));
        expect(
          find.byKey(const ValueKey("credential-return-ground")),
          findsOneWidget,
        );
        switch (interruption) {
          case 'destination':
            rig.destination.value = ('Base Settings', _newColor);
          case 'lock':
            rig.destination.value = ('Locked', _newColor);
            unawaited(rig.enter(CredentialFlow.unlock, CredentialMethod.pin));
          case 'privacy':
            rig.actor.covers.add(const PrivacyCover(2, 2, PrivacyState.locked));
          case 'background':
            TestWidgetsFlutterBinding.ensureInitialized()
                .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
            rig.controller.setForeground(false);
          case 'reduced':
            tester.platformDispatcher.accessibilityFeaturesTestValue =
                const FakeAccessibilityFeatures(disableAnimations: true);
        }
        await _paint(tester);
        expect(
          find.byKey(const ValueKey("credential-return-ground")),
          interruption == 'destination' ? findsOneWidget : findsNothing,
        );
        await tester.pump(const Duration(milliseconds: 224));
        expect(
          find.byKey(const ValueKey("credential-return-ground")),
          findsNothing,
        );
        if (interruption == 'destination') {
          expect(find.text('Settings'), findsNothing);
          expect(_alpha(tester, find.text('Base Settings')), 1);
        }
      },
    );
  }
  testWidgets(
    'Lock enters with its whole PIN page while unlock-to-Home keeps its reveal',
    (tester) async {
      final rig = _Rig();
      await rig.mount(tester);
      rig.destination.value = ('Public pending Lock PIN', _oldColor);
      await tester.pumpAndSettle();
      final running = rig.enter(CredentialFlow.unlock, CredentialMethod.pin);
      await _paint(tester);
      await _frames(
        tester,
        rig,
        leaving: false,
        method: CredentialMethod.pin,
        pixels: true,
      );
      rig.actor.terminal = const CredentialResult(
        CredentialOutcome.completed,
        'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc',
        false,
        null,
      );
      for (var i = 0; i < 6; i++) {
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(i);
      }
      await running;
      await _paint(tester);
      expect(
        find.byKey(const ValueKey("credential-return-ground")),
        findsOneWidget,
      );
      expect(_alpha(tester, find.byKey(const Key('destination'))), 1);
      await _frames(
        tester,
        rig,
        leaving: true,
        method: CredentialMethod.pin,
        pixels: true,
      );
    },
  );
  testWidgets(
    'a destination replacement during entry settles onto the current page only',
    (tester) async {
      final rig = _Rig();
      await rig.mount(tester);
      final running = rig.enter(CredentialFlow.account, CredentialMethod.pin);
      await _paint(tester);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_alpha(tester, find.byType(CredentialRouteForm)), lessThan(1));
      rig.destination.value = ('Base Settings', _newColor);
      await _paint(tester);
      expect(find.text('Settings'), findsNothing);
      expect(_alpha(tester, find.byType(CredentialRouteForm)), 1);
      expect(_alpha(tester, find.text('Base Settings')), 1);
      await rig.controller.perform(CredentialAction.cancel);
      await running;
    },
  );
  testWidgets(
    'cancel during entry retires input before the opaque ground return',
    (tester) async {
      final rig = _Rig();
      await rig.mount(tester);
      final running = rig.enter(CredentialFlow.account, CredentialMethod.pin);
      await _paint(tester);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_alpha(tester, find.byType(CredentialRouteForm)), lessThan(1));
      await rig.controller.perform(CredentialAction.cancel);
      await running;
      await _paint(tester);
      expect(
        _alpha(tester, find.byKey(const ValueKey("credential-return-ground"))),
        1,
      );
      await _frames(
        tester,
        rig,
        leaving: true,
        method: CredentialMethod.pin,
        pixels: true,
      );
    },
  );
  testWidgets(
    'late destination adoption keeps the public return clock continuous',
    (tester) async {
      final rig = _Rig();
      await rig.mount(tester);
      final running = rig.enter(CredentialFlow.account, CredentialMethod.pin);
      await _paint(tester);
      await tester.pumpAndSettle();
      final drain = Completer<CredentialStep>();
      rig.actor.onRevoke = (_) => drain.future;
      final cancelling = rig.controller.perform(CredentialAction.cancel);
      await _paint(tester);
      await tester.pump(const Duration(milliseconds: 80));
      final ground = find.byKey(const ValueKey('credential-return-ground'));
      final alpha = _alpha(tester, ground);
      expect(alpha, inExclusiveRange(0, 1));
      rig.destination.value = ('Returned Settings', _newColor);
      drain.complete(CredentialDone(_operation, rig.actor.terminal));
      await cancelling;
      await running;
      await _paint(tester);
      expect(ground, findsOneWidget);
      expect(_alpha(tester, ground), closeTo(alpha, .00001));
      expect(find.text('Settings'), findsNothing);
      expect(_alpha(tester, find.text('Returned Settings')), 1);
      expect(find.byType(CredentialRouteForm), findsNothing);
      await tester.pumpAndSettle();
      expect(ground, findsNothing);
    },
  );
  testWidgets(
    'a checking cover keeps its existing release and never grows a credential exit copy',
    (tester) async {
      final rig = _Rig();
      await rig.mount(tester);
      final pending = Completer<CredentialStep>();
      rig.actor.onSubmit = (_, _) => pending.future;
      final running = rig.enter(CredentialFlow.account, CredentialMethod.pin);
      await _paint(tester);
      await tester.pump(const Duration(milliseconds: 224));
      for (var i = 0; i < 6; i++) {
        tester.widget<VaultPinKeypad>(find.byType(VaultPinKeypad)).onDigit(i);
      }
      rig.controller.setForeground(false);
      await _paint(tester);
      expect(rig.controller.showsCheckingCover, isTrue);
      expect(find.byType(CredentialRouteForm), findsNothing);
      rig.controller.setForeground(true);
      await _paint(tester);
      expect(rig.controller.showsCheckingCover, isTrue);
      pending.complete(
        const CredentialDone(
          _operation,
          CredentialResult(CredentialOutcome.completed, null, false, null),
        ),
      );
      await running;
      await _paint(tester);
      expect(
        find.byKey(const ValueKey("credential-return-ground")),
        findsNothing,
      );
      final fade = find
          .descendant(
            of: find.byType(VaultBodyReveal).first,
            matching: find.byType(FadeTransition),
          )
          .first;
      expect(tester.widget<FadeTransition>(fade).opacity.value, lessThan(1));
      await tester.pump(const Duration(milliseconds: 160));
      expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
    },
  );
  testWidgets(
    'Reduce Motion settles normal purpose entry and exit immediately',
    (tester) async {
      final rig = _Rig();
      await rig.mount(tester, reduced: true);
      final running = rig.enter(CredentialFlow.account, CredentialMethod.pin);
      await _paint(tester);
      expect(_alpha(tester, find.byType(CredentialRouteForm)), 1);
      await rig.controller.perform(CredentialAction.cancel);
      await running;
      await _paint(tester);
      expect(
        find.byKey(const ValueKey("credential-return-ground")),
        findsNothing,
      );
      expect(_alpha(tester, find.byKey(const Key('destination'))), 1);
    },
  );
}
