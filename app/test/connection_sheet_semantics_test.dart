import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/features/connectivity/widgets/home_connection_warning.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';

const _wifi = ConnectionObservation.networkPath(
  NetworkConnectionStatus.detected,
  {ConnectionInterface.wifi},
  ConnectionSetting.off,
);

const _cellular = ConnectionObservation.networkPath(
  NetworkConnectionStatus.detected,
  {ConnectionInterface.cellular},
  ConnectionSetting.off,
);

void main() {
  setUp(() {
    ConnectionSignalPanel.debugDisableMotion = true;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
  });

  testWidgets(
    'iOS connection sheet announces the current interface alongside its compact value',
    (t) async {
      final semantics = t.ensureSemantics();
      final service = ConnectionFake()
        ..support = ConnectionSupport.iosPath
        ..result = _wifi;
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      final rig = RetirementRig(
        native: CustodyObservationNative(),
        connections: connections,
      );
      addTearDown(() async {
        await rig.dispose();
        connections.dispose();
      });
      await rig.app.refreshInventory();
      await connections.refresh();
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showHomeConnectionWarning(
                  context,
                  rig.app,
                  presentation: HomeConnectionWarningPresentation(),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();

      final wifi = ModelCopy.connectionPath(_wifi)!;
      expect(find.bySemanticsLabel(wifi), findsOneWidget);
      final node = t.getSemantics(find.bySemanticsLabel(wifi));
      expect(node.getSemanticsData().flagsCollection.isLiveRegion, isTrue);
      expect(find.text('Network'), findsOneWidget);
      expect(find.text('Wi-Fi'), findsNWidgets(2));
      expect(find.text(wifi), findsNothing);
      expect(find.textContaining('connection detected'), findsNothing);

      service.result = _cellular;
      await connections.refresh();
      await t.pumpAndSettle();
      final cellular = ModelCopy.connectionPath(_cellular)!;
      expect(find.bySemanticsLabel(cellular), findsOneWidget);
      expect(find.bySemanticsLabel(wifi), findsNothing);
      expect(find.text(cellular), findsNothing);
      expect(find.text('Cellular'), findsOneWidget);
      expect(find.text('Wi-Fi'), findsOneWidget);
      service.result = const ConnectionObservation.networkPath(
        NetworkConnectionStatus.unknown,
        {},
        ConnectionSetting.on,
      );
      await connections.refresh();
      await t.pumpAndSettle();
      expect(find.text('Check settings manually'), findsOneWidget);
      expect(find.text('Vizor Vault checks'), findsOneWidget);
      expect(find.text('Location Services'), findsOneWidget);
      expect(find.text('On'), findsOneWidget);
      expect(find.text('Network'), findsNothing);
      expect(find.bySemanticsLabel(cellular), findsNothing);
      expect(find.text('Ignore until Vizor Vault closes'), findsNothing);
      semantics.dispose();
    },
  );
}
