import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/connection_state_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const wifi = ConnectionObservation(
    support: ConnectionSupport.observed,
    airplaneMode: ConnectionSetting.on,
    wifi: ConnectionSetting.on,
    bluetooth: ConnectionSetting.off,
    locationServices: ConnectionSetting.off,
    usbDebugging: UsbDebuggingSetting.unknown,
  );

  Future<RetirementRig> openApp(ConnectionFake service) async {
    final connections = ConnectionStateController(service)
      ..onLifecycle(AppLifecycleState.resumed);
    final rig = RetirementRig(connections: connections);
    await connections.refresh();
    await rig.app.refreshInventory();
    return rig;
  }

  Future<void> closeApp(RetirementRig rig) async {
    await rig.dispose();
    rig.app.connections!.dispose();
  }

  test('a fresh controller starts blocked for the same Wi-Fi', () async {
    final service = ConnectionFake()..result = wifi;
    final first = await openApp(service);
    first.app.ignoreHomeConnectionWarning(
      walletEpoch: first.app.walletPresentationEpoch,
    );
    expect(first.app.homeConnectionBlocked, isFalse);
    await closeApp(first);

    final restarted = await openApp(service);
    addTearDown(() => closeApp(restarted));
    expect(restarted.app.ignoredOfflineRisk, isFalse);
    expect(restarted.app.homeConnectionBlocked, isTrue);
  });

  test('auto-lock keeps Ignore but a new Bluetooth cause revokes it', () async {
    final service = ConnectionFake()..result = wifi;
    final rig = await openApp(service);
    addTearDown(() => closeApp(rig));
    final app = rig.app;
    final epoch = app.walletPresentationEpoch;
    app.ignoreHomeConnectionWarning(walletEpoch: epoch);
    app.onNativePrivacyCover(const PrivacyCover(5, 1, PrivacyState.open));
    rig.walletSelections.locking();
    app.onNativePrivacyCover(
      const PrivacyCover(6, 2, PrivacyState.lockUnconfirmed),
    );
    await settle();
    expect(app.hasViewingContext, isFalse);
    rig.walletSelections.locked();
    app.onNativePrivacyCover(const PrivacyCover(7, 2, PrivacyState.locked));
    await settle();
    expect(app.hasViewingContext, isTrue);
    expect(app.walletPresentationEpoch, isNot(epoch));
    expect(app.homeConnectionBlocked, isFalse);

    service.result = const ConnectionObservation(
      support: ConnectionSupport.observed,
      airplaneMode: ConnectionSetting.on,
      wifi: ConnectionSetting.on,
      bluetooth: ConnectionSetting.on,
      locationServices: ConnectionSetting.off,
      usbDebugging: UsbDebuggingSetting.unknown,
    );
    await app.connections!.refresh();
    expect(app.ignoredOfflineRisk, isFalse);
    expect(app.homeConnectionBlocked, isTrue);
    app.ignoreHomeConnectionWarning(walletEpoch: epoch);
    expect(app.homeConnectionBlocked, isTrue);
    service.result = wifi;
    await app.connections!.refresh();
    expect(app.homeConnectionBlocked, isTrue);
    app.ignoreHomeConnectionWarning(walletEpoch: app.walletPresentationEpoch);
    expect(app.homeConnectionBlocked, isFalse);
  });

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
        : wifi;
    final offline = support == ConnectionSupport.iosPath
        ? const ConnectionObservation.networkPath(
            NetworkConnectionStatus.notDetected,
            {},
            ConnectionSetting.off,
          )
        : quietConnections;

    test(
      '$support keeps Ignore for known causes across unknown and offline readings',
      () async {
        final service = ConnectionFake()
          ..support = support
          ..result = online;
        final rig = await openApp(service);
        addTearDown(() => closeApp(rig));
        final connections = rig.app.connections!;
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
        expect(app.ignoredOfflineRisk, isTrue);
        expect(app.hasConnectionWarning, isFalse);
        expect(app.homeConnectionBlocked, isFalse);
        expect(app.walletPresentationEpoch, epoch);
        expect(app.canViewRecoveryWords, isTrue);

        service.result = online;
        await connections.refresh();
        expect(app.hasConnectionWarning, isTrue);
        expect(app.homeConnectionBlocked, isFalse);
        expect(app.canViewRecoveryWords, isTrue);
        expect(app.canOpenAccountReveal, isTrue);
        expect(rig.phrase.launches, isEmpty);
      },
    );
  }
}
