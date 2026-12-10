import 'dart:convert';
import 'dart:ui' show CheckedState;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/presentation/device_check_projection.dart';
import 'package:vizor_vault/features/connectivity/widgets/device_check_groups.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/button_semantics_audit.dart';

class _Lock implements ScreenLockAdviceClient {
  @override
  Future<ScreenLockAdvice> read() async => ScreenLockAdvice.set;
}

Map<String, Object?> facts(SemanticsNode n) {
  final d = n.getSemanticsData();
  final children = <int>[];
  n.visitChildren((c) {
    children.add(c.id);
    return true;
  });
  return {
    'node': n.id,
    'identifier': d.identifier,
    'label': d.label,
    'checked': d.flagsCollection.isChecked.toString(),
    'button': d.flagsCollection.isButton,
    'tap': d.hasAction(SemanticsAction.tap),
    'enabled': d.flagsCollection.isEnabled.toString(),
    'size': [n.rect.width, n.rect.height],
    'children': children,
  };
}

void main() {
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    testWidgets(
      'identified Prepare check owns and toggles ${brightness.name}',
      (tester) async {
        configureCaptureViewport(tester, (
          name: '393',
          size: const Size(393, 852),
          textScale: 1,
          brightness: brightness,
        ), safeArea: true);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final handle = tester.ensureSemantics();
        final service = ConnectionFake()
          ..support = ConnectionSupport.iosPath
          ..result = const ConnectionObservation.networkPath(
            NetworkConnectionStatus.notDetected,
            {},
            ConnectionSetting.off,
          );
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        final rig = RetirementRig(
          native: CustodyObservationNative(),
          connections: connections,
        )..empty();
        try {
          await connections.refresh();
          await rig.app.refreshInventory();
          await rig.app.begin();
          rig.app.continueSetupIntroduction();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness, platform: TargetPlatform.iOS),
              builder: (_, child) => RepaintBoundary(
                key: const ValueKey('button-semantics-capture'),
                child: child!,
              ),
              home: ListenableBuilder(
                listenable: rig.app,
                builder: (_, _) => SetupPreparationScreen(
                  controller: rig.app,
                  connections: connections,
                  screenLockAdvice: _Lock(),
                ),
              ),
            ),
          );
          for (var i = 0; i < 30; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          await expectIndependentControls(
            tester,
            screen: 'Prepare identifier/${brightness.name}',
          );
          final checks = [
            DeviceCheckId.airplaneMode,
            DeviceCheckId.wifi,
            DeviceCheckId.bluetooth,
            DeviceCheckId.systemUpdate,
            DeviceCheckId.paper,
          ];
          final observations = <Map<String, Object?>>[];
          for (final check in checks) {
            final label = check == DeviceCheckId.airplaneMode
                    ? 'Turn on Airplane mode'
                    : deviceCheckLabel(check, preparing: true),
                id = deviceCheckIdentifier(check, setup: true);
            Finder row() => find.byWidgetPredicate(
              (w) => w is ConfirmRow && w.label == label,
            );
            await tester.ensureVisible(row());
            await tester.pumpAndSettle();
            final ownerFinder = find.bySemanticsIdentifier(id);
            expect(ownerFinder, findsOneWidget);
            final owner = tester.getSemantics(ownerFinder),
                inner = tester.getSemantics(row());
            final beforeOwner = facts(owner), beforeInner = facts(inner);
            expect(
              owner.id,
              inner.id,
              reason: 'The identifier must name the actual checkbox',
            );
            expect(owner.getSemanticsData().label, label);
            expect(owner.getSemanticsData().identifier, id);
            expect(
              owner.getSemanticsData().flagsCollection.isChecked,
              CheckedState.isFalse,
            );
            expect(owner.getSemanticsData().flagsCollection.isButton, isFalse);
            expect(
              owner.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );
            final children = <SemanticsNode>[];
            owner.visitChildren((c) {
              children.add(c);
              return true;
            });
            expect(children, isEmpty);
            tester.binding.renderViews.single.owner!.semanticsOwner!
                .performAction(owner.id, SemanticsAction.tap);
            await tester.pumpAndSettle();
            final afterIdentifier = (tester.widget<ConfirmRow>(row())).checked;
            expect(
              afterIdentifier,
              isTrue,
              reason: 'One identifier-targeted action must toggle this check',
            );
            expect(
              tester
                  .getSemantics(ownerFinder)
                  .getSemanticsData()
                  .flagsCollection
                  .isChecked,
              CheckedState.isTrue,
            );

            observations.add({
              'identifier': id,
              'label': label,
              'idOwner': beforeOwner,
              'innerControl': beforeInner,
              'checkedAfterIdentifierTap': afterIdentifier,
              'idOwnerAfter': facts(tester.getSemantics(ownerFinder)),
              'innerAfter': facts(tester.getSemantics(row())),
            });
          }
          final check = find.bySemanticsIdentifier(
            'vault.setup.check_protection',
          );
          expect(check, findsOneWidget);
          await tester.ensureVisible(check);
          await tester.pumpAndSettle();
          expect(
            tester
                .getSemantics(check)
                .getSemanticsData()
                .hasAction(SemanticsAction.tap),
            isTrue,
          );
          final observation = {
            'appearance': brightness.name,
            'rows': observations,
            'checkAction': facts(tester.getSemantics(check)),
          };
          debugPrint('PREPARE_ID_REGRESSION ${jsonEncode(observation)}');
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await rig.dispose();
          connections.dispose();
          handle.dispose();
        }
      },
    );
  }
}
