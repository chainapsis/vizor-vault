import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final support in [
    ConnectionSupport.observed,
    ConnectionSupport.iosPath,
  ]) {
    final online = support == ConnectionSupport.iosPath
        ? const ConnectionObservation.networkPath(
            NetworkConnectionStatus.detected,
            {ConnectionInterface.wifi},
            ConnectionSetting.off,
          )
        : const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.off,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.off,
            locationServices: ConnectionSetting.off,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
    final offline = support == ConnectionSupport.iosPath
        ? const ConnectionObservation.networkPath(
            NetworkConnectionStatus.notDetected,
            {},
            ConnectionSetting.off,
          )
        : quietConnections;

    test(
      '$support blocks phrase access and clears override after offline',
      () async {
        final service = ConnectionFake()
          ..support = support
          ..result = online;
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        final rig = RetirementRig(connections: connections);
        addTearDown(() async {
          await rig.dispose();
          connections.dispose();
        });
        await connections.refresh();
        await rig.app.refreshInventory();
        final app = rig.app;
        expect(app.homeConnectionBlocked, isTrue);
        expect(app.canOpenAccountReveal, isFalse);
        expect(app.canViewRecoveryWords, isFalse);
        app.openPhraseView();
        app.acknowledgePhrase(true);
        await app.launchPhraseView();
        expect(app.stage, AppStage.shell);
        expect(rig.phrase.launches, isEmpty);

        app.ignoreHomeConnectionWarning(
          walletEpoch: app.walletPresentationEpoch,
        );
        expect(app.ignoredOfflineRisk, isTrue);
        expect(app.canOpenAccountReveal, isTrue);
        expect(app.canViewRecoveryWords, isTrue);
        service.result = ConnectionObservation.unknown(support);
        await connections.refresh();
        expect(app.ignoredOfflineRisk, isTrue);
        service.result = online;
        await connections.refresh();
        expect(app.homeConnectionBlocked, isFalse);
        expect(app.ignoredOfflineRisk, isTrue);
        final epoch = app.walletPresentationEpoch;
        service.result = offline;
        await connections.refresh();
        expect(app.ignoredOfflineRisk, isFalse);
        expect(app.homeConnectionBlocked, isFalse);
        expect(app.walletPresentationEpoch, epoch);
        expect(app.canViewRecoveryWords, isTrue);

        service.result = online;
        await connections.refresh();
        expect(app.homeConnectionBlocked, isTrue);
        expect(app.canViewRecoveryWords, isFalse);
        expect(app.canOpenAccountReveal, isFalse);
        expect(rig.phrase.launches, isEmpty);
      },
    );
  }
}
