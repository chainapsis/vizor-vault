import 'package:vizor_vault/features/settings/state/app_appearance_controller.dart';
import 'package:vizor_vault/features/settings/state/pin_shuffle_controller.dart';

import 'dart:async';
import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/settings/native/app_appearance_client.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard.dart';

import 'support/vault_semantic_finders.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

// Public synthetic input only; never a stored vault credential.
const _password = 'Public9!';
const _operation =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

/// Lets the Vault keyboard finish entering or leaving. The first frame after
/// an ask starts its clock.
Future<void> _keyboardTravel(WidgetTester tester) async {
  await _paint(tester);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 650));
  await _paint(tester);
}

Finder get _primary => find.byType(VaultSecretTextField).first;
Finder get _confirmation => find.byType(VaultSecretTextField).last;

Color _outline(WidgetTester tester, Finder field) {
  final card = tester.widget<Container>(
    find
        .descendant(
          of: field,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Container && widget.decoration is ShapeDecoration,
          ),
        )
        .first,
  );
  return ((card.decoration! as ShapeDecoration).shape
          as RoundedSuperellipseBorder)
      .side
      .color;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  Future<(CredentialOperationActor, CredentialRouteController)> mount(
    WidgetTester tester, {
    required TargetPlatform platform,
    Brightness brightness = Brightness.light,
    CredentialMethod method = CredentialMethod.pin,
    CredentialFlow flow = CredentialFlow.unlock,
    CredentialPurpose purpose = CredentialPurpose.unlock,
    CredentialFeedback? initialFeedback,
    bool shuffle = false,
    PinShuffleController? pin,
    GlobalKey? boundary,
    CaptureViewport? viewport,
    VaultKeyboardPreference? keyboard,
    int delay = 0,
    Duration Function()? now,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 812)
      ..padding = const FakeViewPadding(top: 50, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 50, bottom: 34);
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = null;
    });
    final native = CredentialOperationActor();
    final controller = CredentialRouteController(
      native,
      vaultKeyboard: keyboard == null ? null : () => keyboard,
      contextFor: (_) => CredentialContext(
        flow,
        signing: flow == CredentialFlow.signing
            ? const CredentialSigningHeader.request()
            : null,
      ),
      now: now,
    );
    native.onSubmit = (operation, _) async => native.need(
      operation,
      purpose: purpose,
      method: method,
      feedback: purpose == CredentialPurpose.set
          ? CredentialFeedback.duplicate
          : CredentialFeedback.mismatch,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await native.dispose();
    });
    final preference = pin ?? (PinShuffleController()..enabled = shuffle);
    if (viewport != null) {
      configureCaptureViewport(tester, viewport, safeArea: true);
    }
    addTearDown(preference.dispose);
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: PinShuffleScope(
          controller: preference,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildAppTheme(viewport?.brightness ?? brightness),
            builder: (_, child) => VaultKeyboardToolbar(
              child: CredentialRoutePresenter(
                credentials: controller,
                child: child!,
              ),
            ),
            home: const Scaffold(body: Text('Public route')),
          ),
        ),
      ),
    );
    unawaited(
      controller.run(
        _operation,
        flow,
        () async => native.need(
          _operation,
          purpose: purpose,
          method: method,
          feedback: initialFeedback ?? CredentialFeedback.none,
          delay: delay,
        ),
      ),
    );
    await _paint(tester);
    if (keyboard != null) await _keyboardTravel(tester);
    return (native, controller);
  }

  final enlarged = captureViewports.singleWhere(
    (v) => v.name == '320-200-light',
  );
  for (final target in ['unlock', 'new', 'confirm']) {
    testWidgets('only an actual edit reveals the obscured $target card once', (
      tester,
    ) async {
      final keyboard = VaultKeyboardPreference();
      addTearDown(keyboard.dispose);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (_) async => {'version': 1, 'enabled': true},
      );
      await keyboard.load();
      final setup = target != 'unlock';
      await mount(
        tester,
        platform: TargetPlatform.android,
        viewport: enlarged,
        method: CredentialMethod.password,
        keyboard: keyboard,
        flow: setup ? CredentialFlow.setupCreate : CredentialFlow.unlock,
        purpose: setup ? CredentialPurpose.set : CredentialPurpose.unlock,
      );
      Future<void> press(String key) async {
        await tester.tap(
          vaultControl('${VaultSemanticIds.vaultKeyboard}.$key'),
        );
        await tester.pump();
      }

      final field = target == 'confirm' ? _confirmation : _primary;
      if (target == 'confirm') {
        await tester.ensureVisible(field);
        await _paint(tester);
        await tester.tap(field);
        await _paint(tester);
      }
      final editor = tester.widget<VaultSecretTextField>(field);
      final body = Scrollable.of(tester.element(field)).position;
      final reading = setup ? body.maxScrollExtent : body.minScrollExtent;
      body.jumpTo(reading);
      await tester.pump(const Duration(milliseconds: 800));
      expect(body.pixels, reading);
      await press('delete');
      expect(body.pixels, reading);
      expect(editor.controller.isEmpty, isTrue);
      await press('key.113');
      final revealed = tester.getRect(field);
      expect(revealed.top, closeTo(107, .1));
      expect(
        revealed.bottom,
        lessThanOrEqualTo(
          tester.getTopLeft(find.byType(VaultButton).last).dy - 12,
        ),
      );
      expect(editor.controller.length, 1);
      expect(editor.focusNode!.hasFocus, isTrue);
      await press('key.113');
      expect(tester.getRect(field), revealed);
      expect(editor.controller.length, 2);
      // A visible card at a different scroll offset stays there.
      body.jumpTo(body.pixels - 4);
      await tester.pump();
      final visible = tester.getRect(field);
      await press('delete');
      expect(tester.getRect(field), visible);
      // Clip only the top edge and delete the final character.
      body.jumpTo(body.pixels + 14);
      await tester.pump();
      expect(tester.getRect(field).top, lessThan(99));
      await press('delete');
      expect(tester.getRect(field), revealed);
      expect(editor.controller.isEmpty, isTrue);
      expect(editor.focusNode!.hasFocus, isTrue);
    });
  }

  testWidgets(
    'enlarged PIN opens on the prompt and fits all digits without clipping',
    (tester) async {
      await mount(
        tester,
        platform: TargetPlatform.android,
        viewport: enlarged,
        shuffle: true,
      );
      final prompt = find.text("Enter a vault's PIN");
      final dots = find.byType(VaultPinDots);
      final method = find.text('Use a password');
      expect(tester.getTopLeft(prompt).dy, greaterThanOrEqualTo(99));
      expect(
        tester.getBottomLeft(prompt).dy,
        lessThanOrEqualTo(tester.getTopLeft(dots).dy),
      );
      expect(tester.getBottomLeft(method).dy, lessThanOrEqualTo(740 - 34));
      final keys = <Rect>[];
      Finder key(int i) => vaultControl('vault.credential.pin.key.$i');
      for (var i = 0; i < 10; i++) {
        final rect = tester.getRect(key(i));
        keys.add(rect);
        expect(rect.size, const Size.square(68));
        final glyph = tester.getRect(find.text('$i'));
        expect(glyph.height, 56);
        expect(rect.deflate(6).contains(glyph.center), isTrue);
        expect(glyph.top - rect.top, closeTo(6, .01));
        expect(rect.bottom - glyph.bottom, closeTo(6, .01));
        expect(rect.top, greaterThan(tester.getBottomLeft(dots).dy));
        expect(rect.bottom, lessThan(tester.getTopLeft(method).dy));
        expect(key(i).hitTestable(), findsOneWidget);
      }
      expect(keys.map((r) => r.top).toSet().length, 4);
      await tester.tap(key(0));
      await tester.pump();
      expect(
        vaultControl(VaultSemanticIds.credentialPinDelete).hitTestable(),
        findsOneWidget,
      );
      for (var i = 0; i < 10; i++) {
        expect(tester.getRect(key(i)), keys[i]);
      }
      final body = Scrollable.of(tester.element(dots)).position;
      body.jumpTo(0);
      await tester.pump();
      expect(tester.getTopLeft(find.text('Vizor Vault')).dy, greaterThan(99));
    },
  );

  for (final timeout in [false, true]) {
    testWidgets(
      'PIN preference ${timeout ? "timeout" : "error"} shuffles once and re-reads on the next prompt',
      (tester) async {
        final first = Completer<Object?>();
        final next = Completer<Object?>();
        var reads = 0;
        final methods = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (call) async {
            methods.add(call.method);
            if (call.method == 'pinShuffleSetupRead') {
              return {'version': 1, 'enabled': true};
            }
            if (++reads == 1) {
              if (timeout) return first.future;
              throw PlatformException(code: 'app_appearance_unavailable');
            }
            return next.future;
          },
        );
        final pin = PinShuffleController();
        final load = pin.load();
        await tester.pump();
        if (!timeout) expect(await load, isFalse);
        final boundary = GlobalKey();
        final viewport = timeout ? captureViewports.last : captureViewports[1];
        final (native, _) = await mount(
          tester,
          platform: TargetPlatform.android,
          pin: pin,
          boundary: boundary,
          viewport: viewport,
        );
        final shuffled = find.bySemanticsLabel('PIN keypad, digits shuffled.');
        final key = vaultControl('vault.credential.pin.key.1');
        int count() =>
            tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length;
        if (timeout) {
          await tester.pump(
            AppAppearanceController.requestTimeout -
                const Duration(milliseconds: 1),
          );
          expect(shuffled, findsNothing);
          expect(key, findsNothing);
          expect(
            find.descendant(
              of: find.byType(VaultPinKeypad),
              matching: find.byType(Text),
            ),
            findsNothing,
          );
          await tester.pump(const Duration(milliseconds: 1));
          expect(await load, isFalse);
        }
        await tester.pumpAndSettle();
        expect(shuffled, findsOneWidget);
        expect(reads, 1);
        expect(pin.confirmed, isNull);
        // Unknown reads as the fresh-installation default without saving it.
        expect(pin.enabled, isTrue);
        expect(find.text('Use a password'), findsOneWidget);
        boundary.currentContext!.findRenderObject()!.markNeedsPaint();
        await tester.pump();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'pin-error',
          viewport: viewport,
          primaryControls: const [],
        );

        await tester.ensureVisible(key);
        await tester.pumpAndSettle();
        await tester.tap(key);
        await tester.pump();
        expect(count(), 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.numpad2);
        await tester.pump();
        expect(count(), 2);
        expect(native.submissions, isEmpty);
        for (var i = 0; i < 4; i++) {
          await tester.tap(key);
          await _paint(tester);
        }
        await tester.pumpAndSettle();
        expect(native.submissions, hasLength(1));
        expect(reads, 2);
        expect(shuffled, findsNothing);
        expect(key, findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
        await tester.pump();
        expect(count(), 0);
        next.complete({'version': 1, 'enabled': false});
        await tester.pumpAndSettle();
        if (timeout) {
          first.complete({'version': 1, 'enabled': true});
          await tester.pumpAndSettle();
        }
        expect(pin.confirmed, isFalse);
        expect(shuffled, findsNothing);
        expect(key, findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
        await tester.pump();
        expect(count(), 1);
        expect(reads, 2);
        expect(
          methods,
          everyElement(isIn(['pinShuffleRead', 'pinShuffleSetupRead'])),
        );
      },
    );
  }

  Future<void> digit(WidgetTester tester) async {
    await tester.tap(find.text('1'));
    await _paint(tester);
  }

  Future<void> enter(WidgetTester tester, Finder field, String value) async {
    await tester.ensureVisible(field);
    await _paint(tester);
    await tester.tap(field);
    await _paint(tester);
    tester.testTextInput.enterText(value);
    await _paint(tester);
  }

  Future<void> typePassword(WidgetTester tester) async {
    for (final character in _password.split('')) {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: character);
    }
    await _paint(tester);
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.tap(find.byType(VaultButton));
    await _paint(tester);
  }

  testWidgets('shuffled PIN survives edits and changes on an actual retry', (
    tester,
  ) async {
    await mount(tester, platform: TargetPlatform.android, shuffle: true);
    List<String> order() => tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(VaultPinKeypad),
            matching: find.byType(Text),
          ),
        )
        .map((t) => t.data!)
        .toList();
    final first = order();
    expect(first, unorderedEquals(List.generate(10, (i) => '$i')));
    for (var i = 0; i < 5; i++) {
      await digit(tester);
      expect(order(), first);
    }
    await digit(tester);
    await tester.pumpAndSettle();
    expect(find.text('That PIN didn’t open a vault.'), findsOneWidget);
    expect(order(), isNot(equals(first)));
  });

  for (final (feedback, message) in [
    (
      CredentialFeedback.faceIDUnavailable,
      'Face ID is unavailable. Check access for Vizor Vault in Settings, then try again.',
    ),
    (
      CredentialFeedback.touchIDUnavailable,
      'Touch ID is unavailable. Check access for Vizor Vault in Settings, then try again.',
    ),
    (
      CredentialFeedback.biometricsUnavailable,
      'Biometrics are unavailable. Check access for Vizor Vault in Settings, then try again.',
    ),
    (
      CredentialFeedback.biometricsLockedOut,
      'Biometrics are locked for now. Unlock your device with its passcode, then try again.',
    ),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '${feedback.name} ${brightness.name} explains the retry on the PIN screen',
        (tester) async {
          final (native, _) = await mount(
            tester,
            platform: TargetPlatform.iOS,
            brightness: brightness,
            initialFeedback: feedback,
          );
          expect(find.text(message), findsOneWidget);
          expect(find.text('That PIN didn’t open a vault.'), findsNothing);
          expect(native.comparisons, 0);
          expect(
            tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
            0,
          );
          await digit(tester);
          expect(find.text(message), findsNothing);
          expect(native.comparisons, 0);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '${platform.name} ${brightness.name} PIN retry clears feedback on first digit and restores a fresh rejection',
        (tester) async {
          final (native, controller) = await mount(
            tester,
            platform: platform,
            brightness: brightness,
          );
          for (var i = 0; i < 6; i++) {
            await digit(tester);
          }
          final failedIdentity = controller.frame!.identity;
          final message = find.text('That PIN didn’t open a vault.');
          expect(message, findsOneWidget);
          expect(
            tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
            0,
          );
          expect(native.comparisons, 1);
          await digit(tester);
          final dots = tester.widget<VaultPinDots>(find.byType(VaultPinDots));
          expect(dots.length, 1);
          expect(dots.error, isFalse);
          expect(message, findsNothing);
          final colors = tester.element(find.byType(VaultPinDots)).colors;
          final fills = tester
              .widgetList<Container>(
                find.descendant(
                  of: find.byType(VaultPinDots),
                  matching: find.byType(Container),
                ),
              )
              .map((dot) => (dot.decoration! as BoxDecoration).color);
          expect(fills, [colors.ink, ...List.filled(5, colors.surfacePressed)]);
          expect(controller.frame!.feedback, CredentialFeedback.mismatch);
          expect(controller.frame!.identity, same(failedIdentity));
          expect(
            native.comparisons,
            1,
            reason: 'Editing never compares a credential',
          );
          await tester.tap(
            find.bySemanticsIdentifier(VaultSemanticIds.credentialPinDelete),
          );
          await _paint(tester);
          expect(
            tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
            0,
          );
          expect(message, findsNothing);
          for (var i = 0; i < 6; i++) {
            await digit(tester);
          }
          expect(native.comparisons, 2);
          expect(controller.frame!.identity, isNot(same(failedIdentity)));
          expect(message, findsOneWidget);
          expect(
            tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
            0,
          );
          await digit(tester);
          expect(message, findsNothing);
          expect(
            tester.widget<VaultPinDots>(find.byType(VaultPinDots)).error,
            isFalse,
          );
          expect(tester.takeException(), isNull);
        },
      );

      for (final combined in [false, true]) {
        testWidgets(
          '${platform.name} ${brightness.name} password retry resets outline and message at unchanged keyboard height combined=$combined',
          (tester) async {
            final (native, controller) = await mount(
              tester,
              platform: platform,
              brightness: brightness,
              method: CredentialMethod.password,
              flow: combined
                  ? CredentialFlow.setupCreate
                  : CredentialFlow.unlock,
              purpose: combined
                  ? CredentialPurpose.set
                  : CredentialPurpose.unlock,
            );
            await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
            tester.view.viewInsets = const FakeViewPadding(bottom: 340);
            await _paint(tester);
            await enter(tester, _primary, _password);
            if (combined) {
              await enter(tester, _confirmation, 'Public8!');
              expect(
                _outline(tester, _confirmation),
                tester.element(_confirmation).colors.danger,
              );
              expect(
                tester.widget<VaultButton>(find.byType(VaultButton)).onPressed,
                isNull,
              );
              expect(native.comparisons, 0);
              await enter(tester, _confirmation, _password);
              expect(
                _outline(tester, _confirmation),
                isNot(tester.element(_confirmation).colors.danger),
              );
            }
            await submit(tester);
            // Equal entries can still be in use by another vault.
            final message = find.text(
              combined
                  ? 'Another vault uses this password. Choose a different password.'
                  : 'That password didn’t open a vault.',
            );
            expect(message, findsOneWidget);
            expect(
              _outline(tester, _primary),
              tester.element(_primary).colors.danger,
            );
            expect(tester.getSize(_primary).height, closeTo(76, .01));
            expect(native.comparisons, 1);
            // Focus, reveal and rejected input do not constitute re-entry.
            await tester.tap(_primary);
            await _paint(tester);
            expect(message, findsOneWidget);
            await tester.tap(find.bySemanticsLabel('Show password'));
            await _paint(tester);
            expect(message, findsOneWidget);
            tester.testTextInput.enterText(' ');
            await _paint(tester);
            expect(message, findsOneWidget);
            // Either field can start a combined-form retry.
            final editor = tester.widget<VaultSecretTextField>(_primary);
            final input = editor.controller;
            final focus = editor.focusNode!;
            await enter(tester, _primary, 'P');
            expect(message, findsNothing);
            expect(input.length, 1);
            expect(focus.hasFocus, isTrue);
            expect(
              tester.widget<VaultSecretTextField>(_primary).controller,
              same(input),
            );
            for (final field in find.byType(VaultSecretTextField).evaluate()) {
              final finder = find.byWidget(field.widget);
              expect(
                tester.widget<VaultSecretTextField>(finder).error,
                isFalse,
              );
              expect(
                _outline(tester, finder),
                isNot(tester.element(finder).colors.danger),
              );
              expect(tester.getSize(finder).height, closeTo(76, .01));
            }
            expect(native.comparisons, 1);
            expect(controller.inputEnabled, isTrue);
            await enter(tester, _primary, _password);
            if (combined) await enter(tester, _confirmation, _password);
            await submit(tester);
            expect(native.comparisons, 2);
            expect(message, findsOneWidget);
            // Also clear the new failure by editing the confirmation itself.
            await enter(tester, combined ? _confirmation : _primary, 'P');
            expect(message, findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets(
      '${platform.name} signing retry restores its ordinary instruction',
      (tester) async {
        final (native, _) = await mount(
          tester,
          platform: platform,
          flow: CredentialFlow.signing,
          purpose: CredentialPurpose.authorize,
          initialFeedback: CredentialFeedback.mismatch,
        );
        expect(find.text('That PIN didn’t open a vault.'), findsOneWidget);
        await digit(tester);
        expect(find.text('That PIN didn’t open a vault.'), findsNothing);
        expect(find.text('Enter your PIN'), findsOneWidget);
        expect(find.text('To sign this request'), findsOneWidget);
        expect(native.comparisons, 0);
      },
    );

    testWidgets(
      '${platform.name} blocked retry cannot dismiss the native delay',
      (tester) async {
        var elapsed = Duration.zero;
        final (native, controller) = await mount(
          tester,
          platform: platform,
          initialFeedback: CredentialFeedback.delayed,
          delay: 60000,
          now: () => elapsed,
        );
        expect(controller.inputEnabled, isFalse);
        expect(find.text('Try again in 1:00'), findsOneWidget);
        await digit(tester);
        expect(
          tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
          0,
        );
        expect(find.text('Try again in 1:00'), findsOneWidget);
        elapsed = const Duration(seconds: 60);
        await tester.pump(const Duration(seconds: 60));
        await _paint(tester);
        expect(controller.inputEnabled, isTrue);
        await digit(tester);
        expect(
          tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
          1,
        );
        expect(find.textContaining('Try again in'), findsNothing);
        expect(native.comparisons, 0);
      },
    );
  }
  testWidgets(
    'Vault keyboard requests one haptic per accepted edit on release',
    (tester) async {
      final keyboard = VaultKeyboardPreference();
      addTearDown(keyboard.dispose);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (_) async => {'version': 1, 'enabled': true},
      );
      await keyboard.load();
      await mount(
        tester,
        platform: TargetPlatform.android,
        method: CredentialMethod.password,
        keyboard: keyboard,
      );
      final field = tester.widget<VaultSecretTextField>(_primary).controller;
      final haptics = <Object?>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          haptics.add(call.arguments);
        }
        return null;
      });
      Finder key(String id) =>
          vaultControl('${VaultSemanticIds.vaultKeyboard}.$id');
      Future<void> press(String id, {bool cancel = false}) async {
        final before = (field.length, haptics.length);
        final gesture = await tester.startGesture(tester.getCenter(key(id)));
        await tester.pump(const Duration(milliseconds: 40));
        expect((field.length, haptics.length), before);
        if (cancel) {
          await gesture.cancel();
        } else {
          await gesture.up();
        }
        await tester.pump();
      }

      await press('delete');
      await press('key.114', cancel: true);
      await press('shift');
      await press('page.1');
      expect(field.length, 0);
      expect(haptics, isEmpty);
      await press('key.49');
      expect(field.length, 1);
      expect(haptics, ['HapticFeedbackType.selectionClick']);
      await press('delete', cancel: true);
      expect(field.length, 1);
      expect(haptics, hasLength(1));
      await press('delete');
      expect(field.length, 0);
      expect(haptics, List.filled(2, 'HapticFeedbackType.selectionClick'));
      for (var i = 0; i < 64; i++) {
        expect(field.editPassword(65), isTrue);
      }
      await press('key.49');
      expect(field.length, 64);
      expect(haptics, hasLength(2));
    },
  );

  for (final combined in [true, false]) {
    testWidgets(
      'Vault keyboard submits without IME and resets on retry paired=$combined',
      (tester) async {
        final keyboard = VaultKeyboardPreference();
        addTearDown(keyboard.dispose);
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformAppAppearanceClient.channel,
          (_) async => {'version': 1, 'enabled': true},
        );
        await keyboard.load();
        final (native, controller) = await mount(
          tester,
          platform: combined ? TargetPlatform.iOS : TargetPlatform.android,
          method: CredentialMethod.password,
          keyboard: keyboard,
          flow: combined ? CredentialFlow.setupCreate : CredentialFlow.unlock,
          purpose: combined ? CredentialPurpose.set : CredentialPurpose.unlock,
        );
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.byType(VaultKeyboard), findsOneWidget);
        Future<void> key(String name) async {
          final control = vaultControl(
            '${VaultSemanticIds.vaultKeyboard}.$name',
          );
          await tester.ensureVisible(control);
          await tester.tap(control);
          await tester.pump();
        }

        for (final field in [_primary, if (combined) _confirmation]) {
          if (combined &&
              tester.widget<VaultSecretTextField>(_primary).controller.length >
                  0) {
            await tester.tap(find.text('Next'));
          } else {
            await tester.ensureVisible(field);
            await _paint(tester);
            await tester.tap(field);
          }
          await _paint(tester);
          await key('page.0');
          await key('shift');
          for (final code in 'Public'.codeUnits) {
            await key('key.$code');
          }
          await key('page.2');
          await key('key.126');
          await key('delete');
          await key('page.1');
          await key('key.57');
          await key('key.33');
          expect(
            tester.widget<VaultSecretTextField>(field).controller.length,
            8,
          );
          expect(tester.testTextInput.hasAnyClients, isFalse);
        }
        await tester.tap(
          find.bySemanticsLabel(
            combined ? 'Show confirm password' : 'Show password',
          ),
        );
        await _paint(tester);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(find.bySemanticsLabel(_password), findsNothing);
        await submit(tester);
        expect(native.comparisons, 1);
        expect(
          tester.widget<VaultSecretTextField>(_primary).controller.isEmpty,
          isTrue,
        );
        expect(tester.testTextInput.hasAnyClients, isFalse);
        await _keyboardTravel(tester);
        await key('key.97');
        controller.clearForPrivacy();
        await _paint(tester);
        expect(find.byType(VaultKeyboard), findsNothing);
      },
    );
  }
  testWidgets('waits for the in-flight read before choosing system input', (
    tester,
  ) async {
    final pref = VaultKeyboardPreference();
    addTearDown(pref.dispose);
    final reply = Completer<Object?>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      PlatformAppAppearanceClient.channel,
      (_) => reply.future,
    );
    unawaited(pref.load());
    await mount(
      tester,
      platform: TargetPlatform.android,
      method: CredentialMethod.password,
      keyboard: pref,
    );
    expect(find.byType(VaultSecretTextField), findsNothing);
    expect(find.byType(VaultKeyboard), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    reply.complete({'version': 1, 'enabled': false});
    await _paint(tester);
    expect(find.byType(VaultKeyboard), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  testWidgets(
    'a failed read uses local input and retries only on the next prompt',
    (tester) async {
      final pref = VaultKeyboardPreference();
      addTearDown(pref.dispose);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (call) async {
          calls.add(call.method);
          if (calls.length == 1) {
            throw PlatformException(code: 'app_appearance_unavailable');
          }
          return {'version': 1, 'enabled': false};
        },
      );
      await pref.load();
      final (native, _) = await mount(
        tester,
        platform: TargetPlatform.android,
        method: CredentialMethod.password,
        keyboard: pref,
      );
      expect(find.byType(VaultKeyboard), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await tester.tap(
        vaultControl('${VaultSemanticIds.vaultKeyboard}.key.97'),
      );
      await _paint(tester);
      expect(
        tester.widget<VaultSecretTextField>(_primary).controller.length,
        1,
      );
      expect(pref.enabled, isNull);
      expect(calls, ['vaultKeyboardRead']);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await typePassword(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _paint(tester);
      expect(native.comparisons, 1);
      expect(calls, ['vaultKeyboardRead', 'vaultKeyboardRead']);
      await _keyboardTravel(tester);
      expect(find.byType(VaultKeyboard), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(
        tester.widget<VaultSecretTextField>(_primary).controller.isEmpty,
        isTrue,
      );
    },
  );

  testWidgets(
    'after a failed read only an explicit switch attaches the system keyboard',
    (tester) async {
      final pref = VaultKeyboardPreference();
      addTearDown(pref.dispose);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (call) async {
          calls.add(call.method);
          if (calls.length == 1) {
            throw PlatformException(code: 'app_appearance_unavailable');
          }
          return {'version': 1, 'enabled': true};
        },
      );
      await pref.load();
      final (native, _) = await mount(
        tester,
        platform: TargetPlatform.android,
        method: CredentialMethod.password,
        keyboard: pref,
      );
      expect(find.byType(VaultKeyboard), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isFalse);

      await tester.tap(
        vaultControl('${VaultSemanticIds.vaultKeyboard}.system'),
      );
      await _keyboardTravel(tester);
      expect(find.byType(VaultKeyboard), findsNothing);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      // The switch is for this prompt; it neither saves nor re-reads.
      expect(pref.enabled, isNull);
      expect(calls, ['vaultKeyboardRead']);

      tester.testTextInput.enterText(_password);
      await _paint(tester);
      await submit(tester);
      expect(native.comparisons, 1);
      // The next prompt reads afresh and is back on the Vault keyboard.
      expect(calls, ['vaultKeyboardRead', 'vaultKeyboardRead']);
      expect(find.byType(VaultKeyboard), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isFalse);
    },
  );

  testWidgets(
    'hardware input edits the focused field and Enter advances then submits',
    (tester) async {
      final pref = VaultKeyboardPreference();
      addTearDown(pref.dispose);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (_) async => {'version': 1, 'enabled': true},
      );
      await pref.load();
      final (native, _) = await mount(
        tester,
        platform: TargetPlatform.iOS,
        method: CredentialMethod.password,
        keyboard: pref,
        flow: CredentialFlow.setupCreate,
        purpose: CredentialPurpose.set,
      );
      for (final field in [_primary, _confirmation]) {
        await tester.sendKeyEvent(LogicalKeyboardKey.space, character: ' ');
        await tester.sendKeyEvent(LogicalKeyboardKey.keyE, character: 'é');
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV, character: 'v');
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.backquote, character: '~');
        final editor = tester.widget<VaultSecretTextField>(field).controller;
        expect(editor.length, 1);
        await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
        expect(editor.isEmpty, isTrue);
        await typePassword(tester);
        expect(editor.length, _password.length);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(native.comparisons, 0);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await _paint(tester);
      }
      expect(native.comparisons, 1);
      expect(tester.testTextInput.hasAnyClients, isFalse);
    },
  );
  testWidgets(
    'Vault keyboard keeps a single editing owner across rotation and hinges',
    (tester) async {
      final pref = VaultKeyboardPreference();
      addTearDown(pref.dispose);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (_) async => {'version': 1, 'enabled': true},
      );
      await pref.load();
      await mount(
        tester,
        platform: TargetPlatform.android,
        method: CredentialMethod.password,
        keyboard: pref,
      );
      final owner = tester.widget<VaultSecretTextField>(_primary).controller;
      await tester.tap(
        vaultControl('${VaultSemanticIds.vaultKeyboard}.key.113'),
      );
      await _paint(tester);
      for (final size in [
        const Size(320, 568),
        const Size(812, 375),
        const Size(900, 700),
      ]) {
        tester.view.physicalSize = size;
        if (size.width == 900) {
          tester.view.displayFeatures = const [
            DisplayFeature(
              bounds: Rect.fromLTWH(438, 0, 24, 700),
              type: DisplayFeatureType.hinge,
              state: DisplayFeatureState.postureHalfOpened,
            ),
          ];
        }
        await _paint(tester);
        final panel = find.byType(VaultKeyboard);
        expect(
          tester.widget<VaultSecretTextField>(_primary).controller,
          same(owner),
        );
        expect(owner.length, 1);
        expect(tester.testTextInput.hasAnyClients, isFalse);
        if (size.width == 900) {
          expect(tester.getRect(_primary).right, lessThanOrEqualTo(438));
          expect(tester.getRect(panel).left, greaterThanOrEqualTo(462));
        } else {
          await tester.ensureVisible(_primary);
          await _paint(tester);
          expect(_primary.hitTestable(), findsOneWidget);
        }
      }
    },
  );

  for (final (flow, purpose) in [
    (CredentialFlow.unlock, CredentialPurpose.unlock),
    (CredentialFlow.signing, CredentialPurpose.authorize),
    (CredentialFlow.setupCreate, CredentialPurpose.set),
  ]) {
    testWidgets('system keyboard starts empty for this prompt only in $flow', (
      tester,
    ) async {
      final pref = VaultKeyboardPreference();
      addTearDown(pref.dispose);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformAppAppearanceClient.channel,
        (call) async {
          calls.add(call.method);
          return {'version': 1, 'enabled': true};
        },
      );
      await pref.load();
      final paired = purpose == CredentialPurpose.set;
      final (native, _) = await mount(
        tester,
        platform: paired ? TargetPlatform.iOS : TargetPlatform.android,
        method: CredentialMethod.password,
        keyboard: pref,
        flow: flow,
        purpose: purpose,
      );
      final fields = tester
          .widgetList<VaultSecretTextField>(find.byType(VaultSecretTextField))
          .toList();
      expect(fields, hasLength(paired ? 2 : 1));
      for (final field in fields) {
        if (field != fields.first) {
          await tester.tap(find.text('Next'));
          await _paint(tester);
        }
        await tester.tap(
          vaultControl('${VaultSemanticIds.vaultKeyboard}.key.97'),
        );
        await _paint(tester);
        await typePassword(tester);
        expect(field.controller.length, _password.length + 1);
      }
      expect(tester.testTextInput.hasAnyClients, isFalse);

      final system = vaultControl('${VaultSemanticIds.vaultKeyboard}.system');
      await tester.tap(system);
      await _keyboardTravel(tester);
      expect(find.byType(VaultKeyboard), findsNothing);
      for (final field in fields) {
        expect(field.controller.isEmpty, isTrue);
      }
      expect(
        tester
            .widget<VaultSecretTextField>(_primary)
            .focusNode!
            .hasPrimaryFocus,
        isTrue,
      );
      expect(tester.testTextInput.hasAnyClients, isTrue);
      // Check every state sent during attachment, including the first.
      final states = tester.testTextInput.log
          .where((call) => call.method == 'TextInput.setEditingState')
          .map((call) => call.arguments['text']);
      expect(states, isNotEmpty);
      expect(states, everyElement(''));
      expect(pref.enabled, isTrue);
      expect(calls, ['vaultKeyboardRead']);

      tester.testTextInput.enterText(_password);
      await _paint(tester);
      expect(fields.first.controller.length, _password.length);
      if (paired) {
        await tester.tap(_confirmation);
        await _paint(tester);
        expect(tester.testTextInput.editingState?['text'], '');
        tester.testTextInput.enterText(_password);
        await _paint(tester);
      }
      await submit(tester);
      expect(native.comparisons, 1);
      expect(system, findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(calls, ['vaultKeyboardRead']);
    });
  }
}
