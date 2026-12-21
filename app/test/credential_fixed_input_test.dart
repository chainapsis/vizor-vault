import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

const _operation =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _duplicate =
    'Another vault uses this password. Choose a different password.';
const _mismatch = 'That password didn’t open a vault.';
final _captureBoundary = GlobalKey();

Future<void> _paint(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

Finder get _form => find.byType(CredentialRouteForm);
Finder get _fields =>
    find.descendant(of: _form, matching: find.byType(VaultSecretTextField));

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });

  Future<void> mount(
    WidgetTester tester,
    TargetPlatform platform, {
    bool setup = false,
    bool failed = false,
  }) async {
    debugDefaultTargetPlatformOverride = platform;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(375, 812)
      ..padding = const FakeViewPadding(top: 47, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    final actor = CredentialOperationActor();
    final flow = setup ? CredentialFlow.setupCreate : CredentialFlow.unlock;
    final controller = CredentialRouteController(
      actor,
      contextFor: (_) => CredentialContext(flow),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      await actor.dispose();
      tester.view.reset();
      debugDefaultTargetPlatformOverride = null;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light, platform: platform),
        builder: (_, child) => RepaintBoundary(
          key: _captureBoundary,
          child: VaultKeyboardToolbar(
            child: CredentialRoutePresenter(
              credentials: controller,
              child: child!,
            ),
          ),
        ),
        home: const Scaffold(body: Text('Public route')),
      ),
    );
    unawaited(
      controller.run(
        _operation,
        flow,
        () async => actor.need(
          _operation,
          purpose: setup ? CredentialPurpose.set : CredentialPurpose.unlock,
          method: CredentialMethod.password,
          feedback: failed
              ? (setup
                    ? CredentialFeedback.duplicate
                    : CredentialFeedback.mismatch)
              : CredentialFeedback.none,
        ),
      ),
    );
    await _paint(tester);
    if (setup) {
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await _paint(tester);
    }
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} zero-inset confirmation stays visible after resize, focus and text-scale changes',
      (tester) async {
        await mount(tester, platform, setup: true);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        Future<void> expectVisible(Finder focused) async {
          await _paint(tester);
          final scroll = Scrollable.of(
            tester.element(focused),
            axis: Axis.vertical,
          );
          final viewport = tester.getRect(find.byWidget(scroll.widget));
          final field = tester.getRect(focused);
          expect(
            tester.widget<VaultSecretTextField>(focused).focusNode!.hasFocus,
            isTrue,
          );
          expect(field.top, greaterThanOrEqualTo(viewport.top));
          expect(field.bottom, lessThanOrEqualTo(viewport.bottom - 12));
          expect(tester.view.viewInsets.bottom, 0);
        }

        tester.view.physicalSize = const Size(812, 375);
        await expectVisible(_fields.last);
        tester
            .widget<VaultSecretTextField>(_fields.first)
            .focusNode!
            .requestFocus();
        await expectVisible(_fields.first);
        tester
            .widget<VaultSecretTextField>(_fields.last)
            .focusNode!
            .requestFocus();
        await expectVisible(_fields.last);
        tester.view.physicalSize = const Size(375, 500);
        await expectVisible(_fields.last);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        await expectVisible(_fields.last);
        expect(tester.takeException(), isNull);
      },
    );
    for (final setup in [false, true]) {
      for (final failed in [false, true]) {
        testWidgets(
          '${platform.name} fixed 76pt password keeps title, focused input and full feedback visible setup=$setup failed=$failed',
          (tester) async {
            await mount(tester, platform, setup: setup, failed: failed);
            await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
            tester.view.viewInsets = const FakeViewPadding(bottom: 340);
            await _paint(tester);
            await tester.pumpAndSettle();
            for (final field in _fields.evaluate()) {
              expect(
                tester.getSize(find.byWidget(field.widget)).height,
                closeTo(76, .01),
              );
            }
            final focused = setup ? _fields.last : _fields.first;
            final position = Scrollable.of(
              tester.element(focused),
              axis: Axis.vertical,
            );
            final viewport = tester.getRect(find.byWidget(position.widget));
            final field = tester.getRect(focused);
            final title = tester.getRect(
              find.descendant(
                of: _form,
                matching: find.byType(CredentialTitle),
              ),
            );
            expect(title.top, greaterThanOrEqualTo(47));
            expect(title.bottom, lessThanOrEqualTo(field.top));
            expect(field.top, greaterThanOrEqualTo(viewport.top));
            expect(field.bottom, lessThanOrEqualTo(viewport.bottom - 12));
            if (!setup) {
              final mark = tester.getRect(
                find.descendant(
                  of: _form,
                  matching: find.byType(VaultLogoMetal),
                ),
              );
              expect(mark.top, greaterThanOrEqualTo(viewport.top));
              expect(mark.height, inInclusiveRange(36, 56));
              expect(title.top, greaterThanOrEqualTo(viewport.top));
            } else {
              expect(
                tester.getRect(find.text('Both entries match')).bottom,
                lessThanOrEqualTo(viewport.bottom),
              );
            }
            if (failed) {
              final message = tester.getRect(
                find.text(setup ? _duplicate : _mismatch),
              );
              expect(message.top, greaterThanOrEqualTo(field.bottom));
              // The fit budget spends trailing blank space before scrolling.
              // Feedback must remain complete, without a fixed empty tail.
              expect(message.bottom, lessThanOrEqualTo(viewport.bottom));
              expect(message.height, greaterThan(20));
              if (setup) expect(message.height, greaterThan(40));
            }
            final dock = tester.getRect(
              find.descendant(of: _form, matching: find.byType(Dock)),
            );
            expect(dock.bottom, closeTo(472, .01));
            if (platform == TargetPlatform.iOS) {
              final check = const Rect.fromLTWH(303, 408, 48, 48);
              final lastAction = setup
                  ? tester.getRect(
                      find.descendant(
                        of: _form,
                        matching: find.byType(VaultButton),
                      ),
                    )
                  : tester.getRect(find.text('Use a 6-digit PIN'));
              expect(lastAction.right, lessThanOrEqualTo(check.left - 16));
              expect(472 - check.bottom, 16);
            }
            expect(tester.takeException(), isNull);
            if (platform == TargetPlatform.iOS &&
                const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                    .isNotEmpty) {
              await captureDesignSurface(
                tester,
                boundaryKey: _captureBoundary,
                scenario:
                    '${setup ? 'setup' : 'unlock'}-${failed ? 'failed' : 'normal'}',
                viewport: (
                  name: '375-light',
                  size: const Size(375, 812),
                  textScale: 1,
                  brightness: Brightness.light,
                ),
                primaryControls: [setup ? 'Continue' : 'Unlock'],
                evidence: {
                  'keyboardInset': 340,
                  'keyboardSource':
                      'controlled widget inset; no OS keyboard pixels',
                },
              );
            }
          },
        );
      }
    }
    testWidgets(
      '${platform.name} constrained input scroll follows keyboard progress and reverses before paint',
      (tester) async {
        await mount(tester, platform, failed: true);
        tester.view.physicalSize = const Size(375, 620);
        await _paint(tester);
        final scroll = Scrollable.of(
          tester.element(_fields.first),
          axis: Axis.vertical,
        ).position;
        final rest = scroll.pixels;
        await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
        final offsets = <double, double>{};
        for (final p in [0.0, .25, .5, .75, 1.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: 340 * p);
          await tester.pump();
          final immediate = scroll.pixels;
          await _paint(tester);
          expect(
            scroll.pixels,
            closeTo(immediate, .01),
            reason: 'no post-frame endpoint correction',
          );
          expect(tester.getSize(_fields.first).height, closeTo(76, .01));
          offsets[p] = scroll.pixels;
        }
        expect(offsets[1]!, greaterThan(rest));
        expect(offsets[.5], closeTo((rest + offsets[1]!) / 2, .5));
        await announceKeyboardFrame(tester, startInset: 340, endInset: 0);
        for (final p in [.75, .5, .25, 0.0]) {
          tester.view.viewInsets = FakeViewPadding(bottom: 340 * p);
          await tester.pump();
          expect(tester.getSize(_fields.first).height, closeTo(76, .01));
        }
        expect(scroll.pixels, closeTo(rest, .01));
        await announceKeyboardFrame(tester, startInset: 0, endInset: 340);
        tester.view.viewInsets = const FakeViewPadding(bottom: 170);
        await tester.pump();
        final interrupted = scroll.pixels;
        await announceKeyboardFrame(tester, startInset: 170, endInset: 0);
        expect(scroll.pixels, closeTo(interrupted, .01));
        tester.view.viewInsets = const FakeViewPadding(bottom: 85);
        await tester.pump();
        expect(scroll.pixels, closeTo((rest + interrupted) / 2, .5));
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pump();
        expect(scroll.pixels, closeTo(rest, .01));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
