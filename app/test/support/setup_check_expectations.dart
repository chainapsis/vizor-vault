import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/presentation/device_check_projection.dart';
import 'package:vizor_vault/features/connectivity/widgets/device_check_groups.dart';

import 'vault_semantic_finders.dart';

/// Assert the visible grouped design and the observed/manual boundary together.
void expectSetupObservationRows(
  WidgetTester tester,
  ConnectionObservation observation, {
  required bool preparing,
  bool phonePasscodeKnown = true,
}) {
  final rows = tester.widgetList<StatusRow>(find.byType(StatusRow)).toList();
  void expectRow(String label, String value, bool safe) {
    final row = rows.singleWhere((row) => row.label == label);
    expect(row.value, value, reason: label);
    expect(row.state, safe ? CheckState.ok : CheckState.warn, reason: label);
  }

  if (phonePasscodeKnown) {
    expectRow(
      preparing ? 'Set a phone passcode' : 'Phone passcode',
      'On',
      true,
    );
  } else {
    expect(rows.where((row) => row.label == 'Set a phone passcode'), isEmpty);
  }
  final checks = DeviceCheckProjection(
    observation: observation,
    support: observation.support,
    setup: true,
    phonePasscode: phonePasscodeKnown
        ? ConnectionSetting.on
        : ConnectionSetting.unknown,
  );
  final completed =
      !preparing && find.text('You confirmed').evaluate().isNotEmpty;
  for (final id in checks.manual) {
    if (completed) {
      expect(
        tester.widget<StatusRow>(find.byKey(ValueKey(id))).state,
        CheckState.ok,
      );
    } else {
      expect(
        vaultControl(deviceCheckIdentifier(id, setup: true)),
        findsOneWidget,
      );
    }
  }
  if (observation.support == ConnectionSupport.iosPath) {
    if (observation.networkStatus != NetworkConnectionStatus.unknown) {
      final safe =
          observation.networkStatus == NetworkConnectionStatus.notDetected;
      expectRow('Network connection', safe ? 'Not detected' : 'Detected', safe);
    } else {
      expect(rows.where((row) => row.label == 'Network connection'), isEmpty);
    }
    if (observation.locationServices != ConnectionSetting.unknown) {
      final safe = observation.locationServices == ConnectionSetting.off;
      expectRow(
        preparing ? 'Turn off Location Services' : 'Location Services',
        safe ? 'Off' : 'On',
        safe,
      );
    }
    expect(
      rows.where((row) => row.value != null && row.label.contains('Bluetooth')),
      isEmpty,
    );
  } else {
    final networkKnown =
        observation.airplaneMode != ConnectionSetting.unknown &&
        observation.wifi != ConnectionSetting.unknown;
    if (networkKnown &&
        (preparing || observation.bluetooth != ConnectionSetting.unknown)) {
      final airplaneOff = observation.airplaneMode == ConnectionSetting.off;
      final wifiOn = observation.wifi == ConnectionSetting.on;
      final bluetoothOn =
          !preparing && observation.bluetooth == ConnectionSetting.on;
      expectRow(
        preparing ? 'Disconnect from all networks' : 'Network & Bluetooth',
        wifiOn
            ? preparing
                  ? 'Wi-Fi'
                  : 'Active'
            : airplaneOff
            ? 'Airplane off'
            : bluetoothOn
            ? 'Active'
            : 'Off',
        !airplaneOff && !wifiOn && !bluetoothOn,
      );
    }
    if (preparing &&
        observation.locationServices != ConnectionSetting.unknown &&
        observation.bluetooth != ConnectionSetting.unknown) {
      final safe =
          observation.locationServices == ConnectionSetting.off &&
          observation.bluetooth == ConnectionSetting.off;
      expectRow(
        'Turn off Location Services & Bluetooth',
        safe ? 'Off' : 'On',
        safe,
      );
    } else if (observation.locationServices != ConnectionSetting.unknown) {
      final safe = observation.locationServices == ConnectionSetting.off;
      expectRow(
        preparing ? 'Turn off Location Services' : 'Location Services',
        safe ? 'Off' : 'On',
        safe,
      );
    }
  }
  expect(find.text('Check manually'), findsNothing);
}
