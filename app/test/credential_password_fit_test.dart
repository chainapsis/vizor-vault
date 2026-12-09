import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_heading_layout.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

const operation =
    'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final size in [
      const Size(412, 915),
      const Size(375, 812),
      const Size(384, 832),
      const Size(320, 740),
    ]) {
      for (final scale in [1.0, 2.0]) {
        for (final (flow, purpose, signing) in [
          (CredentialFlow.unlock, CredentialPurpose.unlock, null),
          (CredentialFlow.change, CredentialPurpose.current, null),
          (CredentialFlow.change, CredentialPurpose.set, null),
          (CredentialFlow.setupCreate, CredentialPurpose.set, null),
          (CredentialFlow.setupRestore, CredentialPurpose.set, null),
          (
            CredentialFlow.signing,
            CredentialPurpose.authorize,
            const CredentialSigningHeader.request(),
          ),
          (
            CredentialFlow.signing,
            CredentialPurpose.authorize,
            const CredentialSigningHeader.vote(),
          ),
          (
            CredentialFlow.signing,
            CredentialPurpose.authorize,
            CredentialSigningHeader.amount('1234567890123456789.12345678 ZEC'),
          ),
        ]) {
          for (final endInset
              in size.width == 384 ? [300.0, 360.0] : [240.0, 337.0]) {
            testWidgets(
              '${platform.name} ${size.width}x${size.height} $scale $flow $purpose ${signing?.kind.name ?? ''} inset=$endInset spends only missing IME room',
              (tester) async {
                debugDefaultTargetPlatformOverride = platform;
                binding.handleAppLifecycleStateChanged(
                  AppLifecycleState.resumed,
                );
                tester.view
                  ..devicePixelRatio = 1
                  ..physicalSize = size
                  ..padding = FakeViewPadding(
                    top: platform == TargetPlatform.iOS ? 47 : 24,
                    bottom: 24,
                  )
                  ..viewPadding = FakeViewPadding(
                    top: platform == TargetPlatform.iOS ? 47 : 24,
                    bottom: 24,
                  );
                tester.platformDispatcher.textScaleFactorTestValue = scale;
                final actor = CredentialOperationActor();
                final controller = CredentialRouteController(
                  actor,
                  contextFor: (_) => CredentialContext(flow, signing: signing),
                );
                addTearDown(() async {
                  await tester.pumpWidget(const SizedBox.shrink());
                  controller.dispose();
                  await actor.dispose();
                  tester.view.reset();
                  tester.platformDispatcher.clearTextScaleFactorTestValue();
                  debugDefaultTargetPlatformOverride = null;
                });
                final boundary = GlobalKey();
                await tester.pumpWidget(
                  RepaintBoundary(
                    key: boundary,
                    child: MaterialApp(
                      theme: buildAppTheme(
                        Brightness.light,
                        platform: platform,
                      ),
                      builder: (_, child) => VaultKeyboardToolbar(
                        child: CredentialRoutePresenter(
                          credentials: controller,
                          child: child!,
                        ),
                      ),
                      home: const Scaffold(),
                    ),
                  ),
                );
                unawaited(
                  controller.run(
                    operation,
                    flow,
                    () async => actor.need(
                      operation,
                      purpose: purpose,
                      method: CredentialMethod.password,
                    ),
                  ),
                );
                for (var i = 0; i < 4; i++) {
                  await tester.pump();
                  await tester.runAsync(
                    () => Future<void>.delayed(Duration.zero),
                  );
                }
                await tester.pumpAndSettle();
                final fields = find.descendant(
                  of: find.byType(CredentialRouteForm),
                  matching: find.byType(VaultSecretTextField),
                );
                final formScroll = find.descendant(
                  of: find.byType(CredentialRouteForm),
                  matching: find.byType(CustomScrollView),
                );
                final tracked = [
                  if (find.byType(VaultLogoMetal).evaluate().isNotEmpty)
                    find.byType(VaultLogoMetal),
                  if (find.byType(CredentialTitle).evaluate().isNotEmpty)
                    find.byType(CredentialTitle),
                  if (find
                      .byType(CredentialSigningHeading)
                      .evaluate()
                      .isNotEmpty)
                    find.byType(CredentialSigningHeading),
                  if (purpose == CredentialPurpose.set)
                    for (final text in [
                      '8–64 characters',
                      'English letters, numbers and symbols',
                      'Both entries match',
                    ])
                      find.text(text),
                  fields.first,
                  if (purpose == CredentialPurpose.set) fields.last,
                ];
                final resting = tracked.map(tester.getRect).toList();
                // Single-field feedback is reserved; paired feedback is absent until an error.
                // Blank paired trailing padding is spent before moving visible content.
                final group = find
                    .descendant(
                      of: formScroll,
                      matching: find.byType(SliverToBoxAdapter),
                    )
                    .first;
                final groupBottom = tester
                    .getBottomLeft(
                      find.byWidget(
                        tester.widget<SliverToBoxAdapter>(group).child!,
                      ),
                    )
                    .dy;
                final samples = <List<Rect>>[];
                var fits = false;
                var frameIndex = 0;
                await announceKeyboardFrame(
                  tester,
                  startInset: 0,
                  endInset: endInset,
                );
                await tester.pump();
                for (final fraction in [
                  0.0,
                  .1,
                  .25,
                  .5,
                  .75,
                  1.0,
                  .75,
                  .5,
                  .25,
                  0.0,
                ]) {
                  if (fraction == .75 &&
                      tester.view.viewInsets.bottom == endInset) {
                    await announceKeyboardFrame(
                      tester,
                      startInset: endInset,
                      endInset: 0,
                    );
                  }
                  tester.view.viewInsets = FakeViewPadding(
                    bottom: endInset * fraction,
                  );
                  await tester.pump(const Duration(milliseconds: 16));
                  samples.add(tracked.map(tester.getRect).toList());
                  if (fraction == 1) {
                    fits =
                        groupBottom - 16 <=
                        tester.getRect(find.byType(VaultButton)).top -
                            (signing == null ? 4 : 16);
                    if (platform == TargetPlatform.android &&
                        size.width == 412 &&
                        scale == 1 &&
                        purpose == CredentialPurpose.set) {
                      expect(
                        fits,
                        isTrue,
                        reason:
                            'A53 paired forms fit without blank error space',
                      );
                    }
                  }
                  final focusedCard = tester.getRect(fields.first);
                  final viewportNow = tester.getRect(formScroll);
                  expect(
                    focusedCard.top,
                    greaterThanOrEqualTo(viewportNow.top - .01),
                    reason: 'Focused card top at IME fraction $fraction',
                  );
                  expect(
                    focusedCard.bottom,
                    lessThanOrEqualTo(viewportNow.bottom - 11.99),
                    reason: 'Focused card bottom at IME fraction $fraction',
                  );
                  final button = tester.getRect(find.byType(VaultButton));
                  expect(
                    button.bottom,
                    lessThanOrEqualTo(size.height - endInset * fraction),
                  );
                  expect(tester.takeException(), isNull);
                  if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
                          .isNotEmpty &&
                      endInset == 337 &&
                      [0, 3, 5].contains(frameIndex) &&
                      ((platform == TargetPlatform.android &&
                              size.width == 412 &&
                              scale == 1) ||
                          (platform == TargetPlatform.iOS &&
                              size.width == 375 &&
                              scale == 1) ||
                          (platform == TargetPlatform.android &&
                              size.width == 320 &&
                              scale == 2))) {
                    await captureDesignSurface(
                      tester,
                      boundaryKey: boundary,
                      scenario:
                          'password-fit-${platform.name}-${flow.name}-${purpose.name}-${signing?.kind.name ?? 'form'}-frame$frameIndex',
                      viewport: (
                        name: '${size.width.toInt()}-${scale.toInt()}',
                        size: size,
                        textScale: scale,
                        brightness: Brightness.light,
                      ),
                      primaryControls: ['Password', 'Continue'],
                      evidence: {
                        'keyboardFraction': fraction,
                        'keyboardEndpoint': endInset,
                        'completeRestingGroupFits': fraction == 1 ? fits : null,
                        'emptyPublicForm': true,
                      },
                    );
                  }
                  frameIndex++;
                }
                if (fits) {
                  for (var i = 0; i < samples.length; i++) {
                    expect(
                      samples[i],
                      resting,
                      reason:
                          'A complete fitting group must stay still at IME frame $i',
                    );
                  }
                }
                await announceKeyboardFrame(
                  tester,
                  startInset: 0,
                  endInset: endInset,
                );
                tester.view.viewInsets = FakeViewPadding(bottom: endInset);
                await tester.pumpAndSettle();
                for (final field in [
                  fields.first,
                  if (purpose == CredentialPurpose.set) fields.last,
                ]) {
                  tester
                      .widget<VaultSecretTextField>(field)
                      .focusNode!
                      .requestFocus();
                  await tester.pumpAndSettle();
                  final viewport = tester.getRect(formScroll);
                  final card = tester.getRect(field);
                  expect(card.top, greaterThanOrEqualTo(viewport.top - .01));
                  expect(
                    card.bottom,
                    lessThanOrEqualTo(viewport.bottom - 11.99),
                  );
                  expect(tester.takeException(), isNull);
                }
              },
            );
          }
        }
      }
    }
  }
}
