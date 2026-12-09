import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/presentation/device_check_projection.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/credential_route_presenter.dart';
import 'package:vizor_vault/features/wallet/widgets/pin_entry_widgets.dart';

import 'recovery_input_screen_test.dart' as input;
import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/credential_operation_actor.dart';
import 'support/design_capture.dart';
import 'support/keyboard_geometry_fixture.dart';

class _LockReading implements ScreenLockAdviceClient {
  final reply = Completer<ScreenLockAdvice>();
  @override
  Future<ScreenLockAdvice> read() => reply.future;
}

String _operation(int n) => n.toRadixString(16).padLeft(64, '0');

class _ConnectionReading extends ConnectionFake {
  final updates = StreamController<ConnectionObservation>.broadcast();
  @override
  Stream<ConnectionObservation> watchPath(int generation) => updates.stream;
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final result in ['known', 'unknown', 'timeout']) {
      final unknown = result != 'known';
      final unanswered = result == 'timeout';
      testWidgets('preparation first readings $platform result=$result', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        final reply = Completer<ConnectionObservation>();
        final ios = platform == TargetPlatform.iOS;
        final service = _ConnectionReading()
          ..support = ios
              ? ConnectionSupport.iosPath
              : ConnectionSupport.observed
          ..onRead = () => reply.future;
        addTearDown(service.updates.close);
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        final lock = _LockReading();
        final rig = RetirementRig(connections: connections)..empty();
        addTearDown(rig.dispose);
        addTearDown(connections.dispose);
        await rig.app.refreshInventory();
        await rig.app.begin();
        rig.app.continueSetupIntroduction();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light, platform: platform),
            home: SetupPreparationScreen(
              controller: rig.app,
              connections: connections,
              screenLockAdvice: lock,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 16));
        final first = <String, Rect>{
          for (final element in find.byType(StatusRow).evaluate())
            (element.widget as StatusRow).label: tester.getRect(
              find.byWidget(element.widget),
            ),
        };
        expect(first, hasLength(ios ? 3 : 5));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Checking…'), findsNWidgets(ios ? 3 : 5));
        expect(
          tester
              .widgetList<StatusRow>(find.byType(StatusRow))
              .every((row) => row.state == CheckState.pending),
          isTrue,
        );
        expect(
          tester
              .widgetList<ConfirmRow>(find.byType(ConfirmRow))
              .map((row) => row.label),
          [
            if (ios) ...[
              'Turn on Airplane Mode',
              'Turn off Wi-Fi',
              'Turn off Bluetooth',
            ],
            'Update the system',
            'Have pen and paper',
          ],
        );
        rig.app.toggleSetupConfirmation(DeviceCheckId.systemUpdate);
        rig.app.toggleSetupConfirmation(DeviceCheckId.paper);
        if (ios) {
          for (final id in [
            DeviceCheckId.airplaneMode,
            DeviceCheckId.wifi,
            DeviceCheckId.bluetooth,
          ]) {
            rig.app.toggleSetupConfirmation(id);
          }
        }
        await tester.pump();
        VaultButton check() => tester.widget<VaultButton>(
          find.widgetWithText(VaultButton, 'Check this phone'),
        );
        expect(check().onPressed, isNull);
        if (!unanswered) {
          lock.reply.complete(
            unknown ? ScreenLockAdvice.unknown : ScreenLockAdvice.set,
          );
        }
        final reading = unknown
            ? ConnectionObservation.unknown(service.support)
            : ios
            ? const ConnectionObservation.networkPath(
                NetworkConnectionStatus.notDetected,
                {},
                ConnectionSetting.off,
              )
            : quietConnections;
        if (unanswered) {
          await tester.pump(const Duration(milliseconds: 283));
          expect(find.byType(CircularProgressIndicator), findsNothing);
          await tester.pump(const Duration(milliseconds: 1));
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(
            tester
                .widgetList<StatusRow>(find.byType(StatusRow))
                .every((row) => row.state == CheckState.pending),
            isTrue,
          );
          await tester.pump(const Duration(milliseconds: 1200));
        } else if (ios) {
          service.updates.add(reading);
        } else {
          reply.complete(reading);
        }
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        if (unknown) {
          expect(find.byType(StatusRow), findsNothing);
          expect(find.byType(ConfirmRow), findsNWidgets(ios ? 8 : 7));
          expect(check().onPressed, isNull);
          for (final id in [
            DeviceCheckId.phonePasscode,
            if (ios) DeviceCheckId.networkPath,
            if (!ios) ...[
              DeviceCheckId.airplaneMode,
              DeviceCheckId.wifi,
              DeviceCheckId.bluetooth,
            ],
            DeviceCheckId.locationServices,
          ]) {
            rig.app.toggleSetupConfirmation(id);
          }
          await tester.pump();
          expect(check().onPressed, isNotNull);
          if (unanswered) {
            // A timed-out request cannot publish its late result. iOS path
            // observation remains live and may publish a later valid sample.
            lock.reply.complete(ScreenLockAdvice.set);
            if (ios) {
              service.updates.add(
                const ConnectionObservation.networkPath(
                  NetworkConnectionStatus.notDetected,
                  {},
                  ConnectionSetting.off,
                ),
              );
            } else {
              reply.complete(quietConnections);
            }
            await tester.pump();
            expect(
              find.byType(StatusRow),
              ios ? findsNWidgets(2) : findsNothing,
            );
            expect(check().onPressed, isNotNull);
          }
        } else {
          for (final element in find.byType(StatusRow).evaluate()) {
            final row = element.widget as StatusRow;
            expect(tester.getRect(find.byWidget(row)), first[row.label]);
          }
          expect(check().onPressed, isNotNull);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final flow in [
      CredentialFlow.setupCreate,
      CredentialFlow.setupRestore,
    ]) {
      for (final outcome in ['rewound', 'cancelled', 'failure', 'inactive']) {
        testWidgets(
          'Confirm Back retires input and bridges only rewind $platform $flow $outcome',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            final actor = CredentialOperationActor();
            final reply = Completer<CredentialStep>();
            actor.onRevoke = (_) => reply.future;
            final presentation = Completer<void>();
            final controller = CredentialRouteController(
              actor,
              contextFor: (flow) => CredentialContext(
                flow,
                resultPresentation: presentation.future,
              ),
            );
            addTearDown(() async {
              await tester.pumpWidget(const SizedBox.shrink());
              controller.dispose();
              await tester.pump();
              await actor.dispose();
            });
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(Brightness.light),
                home: CredentialRoutePresenter(
                  credentials: controller,
                  child: const Scaffold(body: Text('Lock choice')),
                ),
              ),
            );
            final run = controller.run(
              _operation(1),
              flow,
              () async =>
                  actor.need(_operation(1), purpose: CredentialPurpose.confirm),
            );
            // Observe any failure before completing the asynchronous reply.
            final settled = run.then<Object?>(
              (value) => value,
              onError: (Object error) => error,
            );
            await tester.pump();
            var retired = 0;
            // The real form already owns its retirement registration. Its enabled
            // keypad must disappear on Back, and the replacement starts empty.
            final oldIdentity = controller.frame!.identity;
            tester
                .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                .onDigit(1);
            await tester.pump();
            expect(
              tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
              1,
            );
            final back = controller.perform(CredentialAction.back);
            await tester.pump();
            expect(controller.inputEnabled, isFalse);
            expect(controller.frame!.identity, same(oldIdentity));
            expect(controller.phase, CredentialRoutePhase.checking);
            expect(find.text('Confirm PIN'), findsOneWidget);
            expect(
              tester.widget<VaultPinDots>(find.byType(VaultPinDots)).length,
              0,
            );
            expect(
              tester
                  .widget<VaultPinKeypad>(find.byType(VaultPinKeypad))
                  .enabled,
              isFalse,
            );
            if (outcome == 'inactive') controller.setForeground(false);
            reply.complete(
              outcome == 'failure'
                  ? CredentialFailed(
                      _operation(1),
                      CredentialFailureCode.expired,
                    )
                  : CredentialDone(
                      _operation(1),
                      CredentialResult(
                        CredentialOutcome.cancelled,
                        null,
                        false,
                        {
                          'status': outcome == 'cancelled'
                              ? 'cancelled'
                              : 'rewound',
                        },
                      ),
                    ),
            );
            await back;
            await settled;
            await tester.pump();
            if (outcome == 'rewound') {
              expect(controller.frame, isNotNull);
              final nextReply = Completer<CredentialStep>();
              controller
                  .run(_operation(2), flow, () => nextReply.future)
                  .ignore();
              await tester.pump();
              expect(find.text('Confirm PIN'), findsOneWidget);
              expect(controller.inputEnabled, isFalse);
              nextReply.complete(
                actor.need(_operation(2), purpose: CredentialPurpose.set),
              );
              await tester.pump();
              expect(find.text('Set a PIN'), findsOneWidget);
              expect(controller.inputEnabled, isTrue);
              expect(controller.frame!.identity, isNot(same(oldIdentity)));
              controller.registerInputRetirement(
                controller.frame!.identity,
                () => retired++,
              );
              presentation.complete();
              await tester.pump();
              expect(controller.inputEnabled, isTrue);
              actor.onRevoke = null;
              await controller.perform(CredentialAction.back);
              expect(retired, 1);
            } else {
              expect(controller.frame, isNull);
              presentation.complete();
            }
          },
        );
      }
    }
  }

  testWidgets(
    'a unique recovery candidate uses primary colors without resizing or moving',
    (tester) async {
      final (flow, _) = await input.restoreFlow();
      addTearDown(flow.dispose);
      final actor = input.InputActor();
      await input.mount(tester, flow, actor);
      final field = tester.widget<VaultSecretTextField>(
        find.byType(VaultSecretTextField),
      );
      Finder candidate() =>
          find.bySemanticsIdentifier('vault.recovery.input.suggestion.0');
      field.controller.replaceRecoveryPrefix('ab');
      await tester.pump();
      final multi = tester.getRect(candidate());
      final context = tester.element(candidate());
      final colors = context.colors;
      Container chip() => tester.widget<Container>(
        find
            .descendant(of: candidate(), matching: find.byType(Container))
            .first,
      );
      expect((chip().decoration! as ShapeDecoration).color, colors.surface);
      field.controller.replaceRecoveryPrefix('aban');
      await tester.pump();
      final single = tester.getRect(candidate());
      expect(single.topLeft, multi.topLeft);
      expect(single.height, multi.height);
      expect((chip().decoration! as ShapeDecoration).color, colors.primary);
      expect(
        tester
            .widget<Text>(
              find
                  .descendant(of: candidate(), matching: find.byType(Text))
                  .first,
            )
            .style!
            .color,
        colors.onPrimary,
      );
      final pointer = await tester.startGesture(single.center);
      await tester.pump();
      expect(
        (chip().decoration! as ShapeDecoration).color,
        colors.primaryPressed,
      );
      await pointer.cancel();
      await tester.pump();
      await tester.tap(candidate());
      await tester.pump();
      expect(
        find.bySemanticsIdentifier('vault.recovery.input.suggestion.0'),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Word 2 of 24'), findsOneWidget);
    },
  );

  for (final scenario in [
    (name: 'a53', size: Size(412, 915), ime: 331.0),
    (name: 'mini', size: Size(375, 812), ime: 360.0),
  ]) {
    testWidgets(
      'unlock compresses only to fit final keyboard viewport ${scenario.name}',
      (tester) async {
        configureCaptureViewport(tester, (
          name: scenario.name,
          size: scenario.size,
          textScale: 1.0,
          brightness: Brightness.light,
        ), safeArea: true);
        addTearDown(tester.view.reset);
        final actor = CredentialOperationActor();
        final controller = CredentialRouteController(actor);
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
          await tester.pump();
          await actor.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => VaultKeyboardToolbar(
              child: CredentialRoutePresenter(
                credentials: controller,
                child: child!,
              ),
            ),
            home: const Scaffold(),
          ),
        );
        controller
            .run(
              _operation(3),
              CredentialFlow.unlock,
              () async =>
                  actor.need(_operation(3), method: CredentialMethod.password),
            )
            .ignore();
        await tester.pump();
        double mark() =>
            tester.widget<VaultLogoMetal>(find.byType(VaultLogoMetal)).size;
        expect(mark(), 56);
        await announceKeyboardFrame(
          tester,
          startInset: 0,
          endInset: scenario.ime,
        );
        var previous = 56.0;
        for (final fraction in [.25, .5, .75, 1.0]) {
          tester.view.viewInsets = FakeViewPadding(
            bottom: scenario.ime * fraction,
          );
          tester.view.padding = const FakeViewPadding(top: 47);
          await tester.pump();
          await tester.pump();
          expect(mark(), inInclusiveRange(36.0, previous));
          previous = mark();
          if (scenario.name == 'a53') expect(mark(), 56);
        }
        if (scenario.name == 'mini') expect(mark(), lessThan(56));
        final field = tester.getRect(find.byType(VaultSecretTextField));
        final action = tester.getRect(
          find.widgetWithText(VaultButton, 'Unlock'),
        );
        expect(field.bottom + 54, lessThanOrEqualTo(action.top));
        expect(action.bottom, lessThan(scenario.size.height - scenario.ime));
        expect(tester.takeException(), isNull);
      },
    );
  }
}
