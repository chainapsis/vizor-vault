import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_inset_motion.dart';
import 'package:vizor_vault/core/design/motion/credential_page_motion.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_form.dart';

import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

Future<void> paint(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final (size, endpoint) in [
      (const Size(412, 915), 337.0),
      (const Size(375, 812), 337.0),
      (const Size(384, 832), 300.0),
      (const Size(384, 832), 360.0),
    ]) {
      for (final action in [
        'dismiss',
        'submit',
        'cancel',
        'switch',
        'roundtrip',
      ]) {
        testWidgets(
          'public logo geometry ${platform.name} $size $endpoint $action',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            tester.binding.handleAppLifecycleStateChanged(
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
            final actor = CredentialOperationActor();
            final submit = Completer<CredentialStep>();
            actor.onSubmit = (operation, _) => submit.future;
            final flow = action == 'cancel'
                ? CredentialFlow.change
                : CredentialFlow.unlock;
            final controller = CredentialRouteController(
              actor,
              contextFor: (_) => CredentialContext(flow),
            );
            const operation =
                'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
            addTearDown(() async {
              if (!submit.isCompleted) {
                submit.complete(CredentialDone(operation, actor.terminal));
              }
              await tester.pumpWidget(const SizedBox.shrink());
              controller.dispose();
              await actor.dispose();
              tester.view.reset();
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
                  method: CredentialMethod.password,
                  purpose: action == 'cancel'
                      ? CredentialPurpose.current
                      : CredentialPurpose.unlock,
                ),
              ),
            );
            await paint(tester);
            await tester.pump(const Duration(milliseconds: 400));
            final samples = <Map<String, Object?>>[];
            void record(String phase, int frame) {
              final marks = find.byType(VaultLogoMetal);
              final context = tester.element(
                find.byType(CredentialRoutePresenter),
              );
              final pose = find.byWidgetPredicate(
                (widget) =>
                    widget.runtimeType.toString() == 'CredentialPagePose',
              );
              final dynamic poseWidget = pose.evaluate().isEmpty
                  ? null
                  : tester.widget(pose.first);
              samples.add({
                'phase': phase,
                'frame': frame,
                'inset': tester.view.viewInsets.bottom,
                'target': KeyboardInsetScope.targetInsetOf(context),
                'progress': KeyboardInsetScope.progressOf(context),
                'pageOffset': poseWidget?.offset.value,
                'marks': [
                  for (final element in marks.evaluate())
                    {
                      'top': tester.getRect(find.byWidget(element.widget)).top,
                      'width': tester
                          .getSize(find.byWidget(element.widget))
                          .width,
                    },
                ],
              });
            }

            await announceKeyboardFrame(
              tester,
              startInset: 0,
              endInset: endpoint,
            );
            for (var i = 0; i <= 15; i++) {
              tester.view.viewInsets = FakeViewPadding(
                bottom: endpoint * i / 15,
              );
              await tester.pump(const Duration(milliseconds: 16));
            }
            await paint(tester);
            record('before', 0);
            if (action == 'submit') {
              tester.testTextInput.enterText('Public9!');
              await paint(tester);
              tester
                  .widget<VaultButton>(
                    find.descendant(
                      of: find.byType(CredentialRouteForm),
                      matching: find.byType(VaultButton),
                    ),
                  )
                  .onPressed!();
            } else if (action == 'cancel') {
              await controller.perform(CredentialAction.cancel);
            } else if ((action == 'switch' || action == 'roundtrip')) {
              await controller.perform(CredentialAction.switchToPin);
            } else {
              FocusManager.instance.primaryFocus?.unfocus();
            }
            await paint(tester);
            record('after-action', 0);
            await announceKeyboardFrame(
              tester,
              startInset: endpoint,
              endInset: 0,
            );
            for (var i = 0; i <= 20; i++) {
              tester.view.viewInsets = FakeViewPadding(
                bottom: endpoint * (1 - i / 20),
              );
              await tester.pump(
                i == 0 ? Duration.zero : const Duration(milliseconds: 16),
              );
              record('closing', i);
              if (action == 'roundtrip' && i == 10) {
                record('before-reverse', i);
                await controller.perform(CredentialAction.switchToPassword);
                await paint(tester);
                record('after-reverse', i);
              }
            }
            Map<String, Object?> markOf(Map<String, Object?> sample) =>
                (sample['marks'] as List).single as Map<String, Object?>;
            void continuous(String before, String after) {
              final a = markOf(samples.firstWhere((s) => s['phase'] == before));
              final b = markOf(samples.firstWhere((s) => s['phase'] == after));
              expect(b['width'], closeTo(a['width'] as double, .01));
              expect(b['top'], closeTo(a['top'] as double, .01));
            }

            continuous('before', 'after-action');
            if (action == 'roundtrip') {
              continuous('before-reverse', 'after-reverse');
            }
            final first = markOf(samples.first);
            final closing = samples
                .where((s) => s['phase'] == 'closing')
                .toList();
            for (final sample in closing) {
              if (action == 'cancel' && (sample['marks'] as List).isEmpty) {
                expect(
                  (sample['frame'] as int) * 16,
                  greaterThanOrEqualTo(
                    CredentialPageMotion.duration.inMilliseconds,
                  ),
                );
                expect(sample['pageOffset'], isNull);
                continue;
              }
              final mark = markOf(sample);
              final insetFraction = (sample['inset'] as double) / endpoint;
              final pageOffset = action == 'cancel'
                  ? sample['pageOffset'] as double
                  : 0.0;
              expect(
                mark['width'],
                closeTo(
                  56 + ((first['width'] as double) - 56) * insetFraction,
                  .01,
                ),
              );
              final restTop =
                  (platform == TargetPlatform.iOS ? 47.0 : 24.0) + 68;
              expect(
                mark['top'],
                closeTo(
                  restTop +
                      ((first['top'] as double) - restTop) * insetFraction +
                      pageOffset,
                  .01,
                ),
              );
            }
            if (action == 'cancel') {
              expect(closing.last['marks'], isEmpty);
            }
            const path = String.fromEnvironment('LOGO_PROBE_DIRECTORY');
            if (path.isNotEmpty) {
              final directory = Directory(path)..createSync(recursive: true);
              File(
                '${directory.path}/${platform.name}-${size.width.toInt()}-${endpoint.toInt()}-$action.json',
              ).writeAsStringSync(jsonEncode(samples));
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }
}
