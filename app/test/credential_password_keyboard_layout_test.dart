import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

const _operation =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _ruleLabels = [
  '8–64 characters',
  'English letters, numbers and symbols',
  'Both entries match',
];

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

Finder get _fields => find.descendant(
  of: find.byType(CredentialRouteForm),
  matching: find.byType(VaultSecretTextField),
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });

  Future<CredentialOperationActor> mount(
    WidgetTester tester,
    TargetPlatform platform,
    CredentialFlow flow, {
    Size size = const Size(375, 812),
    double scale = 1,
    double safeTop = 47,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = FakeViewPadding(top: safeTop, bottom: 34)
      ..viewPadding = FakeViewPadding(top: safeTop, bottom: 34);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    final actor = CredentialOperationActor();
    actor.onSubmit = (operation, _) async => actor.need(
      operation,
      purpose: CredentialPurpose.set,
      method: CredentialMethod.password,
      feedback: CredentialFeedback.confirmationMismatch,
    );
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
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    unawaited(
      controller.run(
        _operation,
        flow,
        () async => actor.need(
          _operation,
          purpose: CredentialPurpose.set,
          method: CredentialMethod.password,
        ),
      ),
    );
    await _paint(tester);
    return actor;
  }

  for (final flow in [
    CredentialFlow.setupCreate,
    CredentialFlow.setupRestore,
    CredentialFlow.change,
  ]) {
    testWidgets('${flow.name} preserves the original closed and open layout', (
      tester,
    ) async {
      await mount(tester, TargetPlatform.iOS, flow, safeTop: 50);
      final change = flow == CredentialFlow.change;
      // Measured on the parent layout before this motion change, at 375×812.
      final samples = change
          ? [
              (0.0, 202.0, 266.0, 352.0, [441.0, 473.0, 505.0]),
              (310.0, 102.0, 154.0, 240.0, [329.0, 361.0, 393.0]),
              (337.0, 102.0, 150.0, 236.0, [321 + 1 / 6, 345.5, 369 + 5 / 6]),
            ]
          : [
              (0.0, 118.0, 182.0, 268.0, [357.0, 389.0, 421.0]),
              (310.0, 110.0, 158.0, 244.0, [332 + 1 / 3, 363.0, 393 + 2 / 3]),
              (337.0, 103.0, 151.0, 237.0, [322.0, 346.0, 370.0]),
            ];
      for (final (inset, title, primary, confirmation, rules) in samples) {
        await announceKeyboardFrame(
          tester,
          startInset: tester.view.viewInsets.bottom,
          endInset: inset,
        );
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.byType(CredentialTitle)).dy,
          closeTo(title, .01),
        );
        expect(tester.getTopLeft(_fields.first).dy, closeTo(primary, .01));
        expect(tester.getTopLeft(_fields.last).dy, closeTo(confirmation, .01));
        for (var i = 0; i < rules.length; i++) {
          expect(
            tester.getTopLeft(find.text(_ruleLabels[i])).dy,
            closeTo(rules[i], .01),
          );
        }
        expect(tester.getSize(_fields.first), const Size(327, 76));
        final button = tester.getRect(find.byType(VaultButton));
        expect(
          button,
          Rect.fromLTWH(
            24,
            inset == 0 ? 724 : 746 - inset,
            inset == 0 ? 327 : 263,
            54,
          ),
        );
      }
    });
    testWidgets(
      '${flow.name} paired form shrinks monotonically between the existing endpoints',
      (tester) async {
        await mount(tester, TargetPlatform.iOS, flow, safeTop: 50);
        await tester.pumpAndSettle();
        final resting = tester.getRect(_fields.first);
        Future<void> move(double inset, {required bool rising}) async {
          final tracked = [
            find.byType(CredentialTitle),
            _fields.first,
            _fields.last,
            for (final label in _ruleLabels) find.text(label),
          ];
          final before = [
            for (final finder in tracked) tester.getTopLeft(finder).dy,
          ];
          tester.view.viewInsets = FakeViewPadding(bottom: inset);
          await tester.pump(const Duration(milliseconds: 16));
          final after = tester.getRect(_fields.first);
          expect(after.height, closeTo(76, .01));
          expect(tester.getSize(_fields.last).height, closeTo(76, .01));
          for (var i = 0; i < tracked.length; i++) {
            expect(
              tester.getTopLeft(tracked[i]).dy,
              rising
                  ? lessThanOrEqualTo(before[i] + .01)
                  : greaterThanOrEqualTo(before[i] - .01),
            );
          }
          expect(tester.takeException(), isNull);
        }

        await announceKeyboardFrame(tester, startInset: 0, endInset: 334);
        for (final inset in [40.0, 80.0, 140.0, 200.0, 240.0]) {
          await move(inset, rising: true);
        }
        final beforeRetarget = tester.getRect(_fields.first);
        await announceKeyboardFrame(tester, startInset: 240, endInset: 378);
        await tester.pump();
        expect(
          tester.getRect(_fields.first),
          beforeRetarget,
          reason: 'An announced Passwords row cannot move the current layout',
        );
        for (final inset in [260.0, 300.0, 340.0, 378.0]) {
          await move(inset, rising: true);
        }
        final settled = tester.getRect(_fields.first);
        await tester.tap(_fields.last);
        await _paint(tester);
        expect(
          tester.getRect(_fields.first),
          settled,
          reason: 'Switching between two visible fields needs no correction',
        );
        await announceKeyboardFrame(tester, startInset: 378, endInset: 0);
        for (final inset in [340.0, 300.0]) {
          await move(inset, rising: false);
        }
        final beforeReversal = tester.getRect(_fields.first);
        await announceKeyboardFrame(tester, startInset: 300, endInset: 378);
        await tester.pump();
        expect(tester.getRect(_fields.first), beforeReversal);
        for (final inset in [330.0, 360.0, 378.0]) {
          await move(inset, rising: true);
        }
        expect(tester.getRect(_fields.first), settled);
        await announceKeyboardFrame(tester, startInset: 378, endInset: 0);
        for (final inset in [340.0, 280.0, 200.0, 100.0, 0.0]) {
          await move(inset, rising: false);
        }
        expect(tester.getRect(_fields.first), resting);
      },
    );
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    if (platform == TargetPlatform.iOS) {
      for (final flow in [
        CredentialFlow.setupCreate,
        CredentialFlow.setupRestore,
        CredentialFlow.change,
      ]) {
        testWidgets(
          'iOS ${flow.name} field transfer keeps the whole page and dismiss control steady during accessory resizing',
          (tester) async {
            await mount(tester, platform, flow, safeTop: 50);
            final tracked = [
              find.byType(CredentialTitle),
              _fields.first,
              _fields.last,
              for (final label in _ruleLabels) find.text(label),
              find.byType(VaultButton),
            ];
            final closed = tracked.map(tester.getRect).toList();
            await announceKeyboardFrame(tester, startInset: 0, endInset: 337);
            tester.view.viewInsets = const FakeViewPadding(bottom: 337);
            await tester.pumpAndSettle();
            final opened = tracked.map(tester.getRect).toList();
            final check = find.bySemanticsIdentifier('vault.keyboard.dismiss');
            final checkBefore = tester.getRect(check);
            tester
                .widget<VaultSecretTextField>(_fields.last)
                .focusNode!
                .requestFocus();
            await _paint(tester);
            expect(tracked.map(tester.getRect).toList(), opened);
            var previous = 337.0;
            for (final inset in [310.0, 337.0, 344.0, 337.0]) {
              await announceKeyboardFrame(
                tester,
                startInset: previous,
                endInset: inset,
              );
              tester.view.viewInsets = FakeViewPadding(bottom: inset);
              await tester.pump(const Duration(milliseconds: 16));
              expect(tracked.map(tester.getRect).toList(), opened);
              expect(tester.getRect(check), checkBefore);
              await tester.pumpAndSettle();
              expect(tracked.map(tester.getRect).toList(), opened);
              expect(tester.getRect(check), checkBefore);
              previous = inset;
            }
            await announceKeyboardFrame(tester, startInset: 337, endInset: 0);
            tester.view.viewInsets = FakeViewPadding.zero;
            await tester.pumpAndSettle();
            expect(tracked.map(tester.getRect).toList(), closed);
            expect(check, findsNothing);
            await announceKeyboardFrame(tester, startInset: 0, endInset: 310);
            tester.view.viewInsets = const FakeViewPadding(bottom: 310);
            await tester.pumpAndSettle();
            expect(
              tester.getRect(find.byType(VaultButton)).top,
              closeTo(opened.last.top + 27, .01),
              reason: 'A new keyboard session uses its own endpoint',
            );
          },
        );
        testWidgets(
          'iOS ${flow.name} Passwords accessory keeps both whole cards after confirmation keyboard resize',
          (tester) async {
            await mount(tester, platform, flow, safeTop: 50);
            await announceKeyboardFrame(tester, startInset: 0, endInset: 334);
            tester.view.viewInsets = const FakeViewPadding(bottom: 334);
            await _paint(tester);
            final scroll = Scrollable.of(
              tester.element(_fields.first),
              axis: Axis.vertical,
            );
            await announceKeyboardFrame(tester, startInset: 334, endInset: 344);
            tester.view.viewInsets = const FakeViewPadding(bottom: 344);
            await tester.tap(_fields.last);
            await _paint(tester);
            final viewport = tester.getRect(find.byWidget(scroll.widget));
            final first = tester.getRect(_fields.first);
            final rules = tester.getRect(find.text(_ruleLabels.last));
            expect(
              first.top,
              greaterThanOrEqualTo(viewport.top),
              reason:
                  'Both cards and all rules fit after reducing the empty footer gap: $first / $viewport / $rules',
            );
            expect(first.height, 76);
            expect(tester.getSize(_fields.last).height, closeTo(76, .01));
            expect(rules.bottom, lessThanOrEqualTo(viewport.bottom - 4));
            expect(
              tester.getRect(_fields.last).bottom,
              lessThanOrEqualTo(viewport.bottom - 12),
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
    for (final flow in [
      CredentialFlow.setupCreate,
      CredentialFlow.setupRestore,
      CredentialFlow.change,
    ]) {
      testWidgets(
        '${platform.name} ${flow.name} confirmation border follows native mismatch threshold',
        (tester) async {
          final actor = await mount(tester, platform, flow);
          Future<void> enter(Finder field, String value) async {
            tester
                .widget<VaultSecretTextField>(field)
                .focusNode!
                .requestFocus();
            await _paint(tester);
            tester.testTextInput.enterText(value);
            await _paint(tester);
          }

          // Explicitly public synthetic inputs, never stored credentials.
          await enter(_fields.first, 'Public9!');
          for (final sample in [
            (value: '', error: false),
            (value: 'Other', error: false),
            (value: 'Other9!!', error: true),
            (value: 'Other9!!!', error: true),
            (value: 'Public9!', error: false),
          ]) {
            await enter(_fields.last, sample.value);
            expect(
              tester.widget<VaultSecretTextField>(_fields.last).error,
              sample.error,
            );
            expect(
              tester.widget<VaultSecretTextField>(_fields.first).error,
              isFalse,
            );
            expect(actor.comparisons, 0);
          }
          await enter(_fields.first, 'Changed9!');
          expect(
            tester.widget<VaultSecretTextField>(_fields.last).error,
            isFalse,
            reason: 'Confirmation is shorter after a primary edit.',
          );
          await enter(_fields.first, 'Changed!');
          expect(
            tester.widget<VaultSecretTextField>(_fields.last).error,
            isTrue,
          );
          expect(find.text('Passwords didn’t match. Try again.'), findsNothing);
        },
      );
      testWidgets(
        '${platform.name} ${flow.name} feedback transition keeps card spacing and full guidance',
        (tester) async {
          final actor = await mount(tester, platform, flow);
          await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
          tester.view.viewInsets = const FakeViewPadding(bottom: 340);
          await _paint(tester);
          Future<void> enter(Finder field, String value) async {
            tester
                .widget<VaultSecretTextField>(field)
                .focusNode!
                .requestFocus();
            await _paint(tester);
            tester.testTextInput.enterText(value);
            await _paint(tester);
          }

          double cardGap() =>
              tester.getTopLeft(_fields.last).dy -
              tester.getBottomLeft(_fields.first).dy;
          await enter(_fields.first, 'Public9!');
          await enter(_fields.last, 'Public9!');
          final gap = cardGap();
          await tester.tap(find.byType(VaultButton));
          await _paint(tester);
          await tester.pump(const Duration(milliseconds: 500));
          expect(actor.comparisons, 1);
          final message = find.text('Passwords didn’t match. Try again.');
          expect(message, findsOneWidget);
          expect(cardGap(), gap);
          tester
              .widget<VaultSecretTextField>(_fields.last)
              .focusNode!
              .requestFocus();
          await _paint(tester);
          final scroll = Scrollable.of(
            tester.element(_fields.last),
            axis: Axis.vertical,
          );
          final viewport = tester.getRect(find.byWidget(scroll.widget));
          if (flow != CredentialFlow.change) {
            expect(
              viewport.top -
                  tester.getRect(find.byType(CredentialTitle)).bottom,
              greaterThanOrEqualTo(12),
              reason: 'The pinned heading gap must survive failure scrolling.',
            );
          }
          expect(
            tester.getRect(message).bottom,
            lessThanOrEqualTo(viewport.bottom - 12),
          );
          final beforeEdit = tester.getRect(_fields.last);
          await enter(_fields.last, 'P');
          expect(message, findsNothing);
          expect(cardGap(), gap);
          expect(tester.getRect(_fields.last), beforeEdit);
          expect(
            tester
                .widget<VaultSecretTextField>(_fields.last)
                .focusNode!
                .hasFocus,
            isTrue,
          );
          expect(tester.getSize(_fields.last).height, closeTo(76, .01));
          expect(tester.takeException(), isNull);
        },
      );
      for (final inset in [240.0, 300.0, 340.0]) {
        testWidgets(
          '${platform.name} ${flow.name} preserves fitting password group on confirmation tap inset=$inset',
          (tester) async {
            await mount(tester, platform, flow);
            await announceKeyboardFrame(tester, startInset: 0, endInset: inset);
            tester.view.viewInsets = FakeViewPadding(bottom: inset);
            await _paint(tester);
            final scroll = Scrollable.of(
              tester.element(_fields.first),
              axis: Axis.vertical,
            );
            final viewport = tester.getRect(find.byWidget(scroll.widget));
            final before = scroll.position.pixels;
            final first = tester.getRect(_fields.first);
            final rulesBottom = tester
                .getRect(find.text(_ruleLabels.last))
                .bottom;
            final groupFits =
                first.top >= viewport.top &&
                rulesBottom <= viewport.bottom - 12;
            await tester.tap(_fields.last);
            await _paint(tester);
            if (groupFits) {
              expect(
                scroll.position.pixels,
                closeTo(before, .01),
                reason: 'Changing focus must not scroll a fully visible group.',
              );
              expect(
                tester.getRect(_fields.first).top,
                greaterThanOrEqualTo(viewport.top),
              );
            }
            final focused = tester.getRect(_fields.last);
            expect(focused.top, greaterThanOrEqualTo(viewport.top));
            expect(focused.bottom, lessThanOrEqualTo(viewport.bottom - 12));
            expect(
              tester.getRect(find.text(_ruleLabels.last)).bottom,
              lessThanOrEqualTo(viewport.bottom - 12),
            );
            for (final field in _fields.evaluate()) {
              expect(tester.getSize(find.byWidget(field.widget)).height, 76);
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
    testWidgets(
      '${platform.name} keyboard rule circles retain visible spacing',
      (tester) async {
        await mount(tester, platform, CredentialFlow.setupCreate);
        await announceKeyboardFrame(tester, startInset: 0, endInset: 300);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await _paint(tester);
        final glyphs = find.byType(StatusGlyph);
        expect(glyphs, findsNWidgets(3));
        for (var i = 1; i < 3; i++) {
          expect(
            tester.getTopLeft(glyphs.at(i)).dy -
                tester.getBottomLeft(glyphs.at(i - 1)).dy,
            greaterThanOrEqualTo(4),
          );
        }
      },
    );
    testWidgets('${platform.name} fitting rules keep their resting spacing', (
      tester,
    ) async {
      await mount(tester, platform, CredentialFlow.setupCreate);
      final glyphs = find.byType(StatusGlyph);
      final rest =
          tester.getTopLeft(glyphs.at(1)).dy -
          tester.getBottomLeft(glyphs.first).dy;
      await announceKeyboardFrame(tester, startInset: 0, endInset: 240);
      tester.view.viewInsets = const FakeViewPadding(bottom: 240);
      await _paint(tester);
      expect(
        tester.getTopLeft(glyphs.at(1)).dy -
            tester.getBottomLeft(glyphs.first).dy,
        closeTo(rest, .01),
      );
    });
    for (final layout in [
      (size: const Size(320, 568), scale: 1.0, inset: 240.0),
      (size: const Size(320, 740), scale: 2.0, inset: 280.0),
    ]) {
      for (final flow in [
        CredentialFlow.setupCreate,
        CredentialFlow.setupRestore,
        CredentialFlow.change,
      ]) {
        testWidgets(
          '${platform.name} ${flow.name} constrained password fields and rules remain scroll accessible ${layout.size} scale=${layout.scale}',
          (tester) async {
            await mount(
              tester,
              platform,
              flow,
              size: layout.size,
              scale: layout.scale,
            );
            await announceKeyboardFrame(
              tester,
              startInset: 0,
              endInset: layout.inset,
            );
            tester.view.viewInsets = FakeViewPadding(bottom: layout.inset);
            await _paint(tester);
            for (final field in [_fields.first, _fields.last]) {
              tester
                  .widget<VaultSecretTextField>(field)
                  .focusNode!
                  .requestFocus();
              await _paint(tester);
              final scroll = Scrollable.of(
                tester.element(field),
                axis: Axis.vertical,
              );
              final viewport = tester.getRect(find.byWidget(scroll.widget));
              final input = tester.getRect(field);
              expect(input.height, greaterThanOrEqualTo(76));
              expect(input.top, greaterThanOrEqualTo(viewport.top));
              expect(input.bottom, lessThanOrEqualTo(viewport.bottom - 12));
              scroll.position.jumpTo(scroll.position.maxScrollExtent);
              await _paint(tester);
              expect(
                tester.getRect(find.text(_ruleLabels.last)).bottom,
                lessThanOrEqualTo(viewport.bottom - 12),
              );
            }
            final confirmationFocus = tester
                .widget<VaultSecretTextField>(_fields.last)
                .focusNode!;
            expect(confirmationFocus.hasFocus, isTrue);
            final scroll = Scrollable.of(
              tester.element(_fields.last),
              axis: Axis.vertical,
            );
            // Keep confirmation focused while an ordinary scroll layout
            // visits the earlier field, without an outside pointer dismiss.
            scroll.position.jumpTo(0);
            await _paint(tester);
            expect(scroll.position.pixels, closeTo(0, .01));
            expect(confirmationFocus.hasFocus, isTrue);
            final viewport = tester.getRect(find.byWidget(scroll.widget));
            final primary = tester.getRect(_fields.first);
            scroll.position.jumpTo(
              (primary.top - viewport.top).clamp(
                0.0,
                scroll.position.maxScrollExtent,
              ),
            );
            await _paint(tester);
            await tester.tap(_fields.first);
            await _paint(tester);
            expect(
              tester
                  .widget<VaultSecretTextField>(_fields.first)
                  .focusNode!
                  .hasFocus,
              isTrue,
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
