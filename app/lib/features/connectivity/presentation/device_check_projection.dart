import '../native/connection_state_client.dart';

/// Public advice only. These facts and acknowledgments grant no native authority.
enum DeviceCheckId {
  phonePasscode,
  networkPath,
  airplaneMode,
  wifi,
  bluetooth,
  locationServices,
  systemUpdate,
  paper,
}

enum DeviceCheckValue { on, off, detected, notDetected, pending }

typedef ObservedDeviceCheck = ({DeviceCheckId id, DeviceCheckValue value});

bool deviceCheckIsSafe(ObservedDeviceCheck fact) => switch (fact.id) {
  DeviceCheckId.phonePasscode ||
  DeviceCheckId.airplaneMode => fact.value == DeviceCheckValue.on,
  _ =>
    fact.value == DeviceCheckValue.off ||
        fact.value == DeviceCheckValue.notDetected,
};

final class DeviceCheckProjection {
  // The iOS offline check already shows the path result in its heading.
  DeviceCheckProjection.iosOfflineChecklist() {
    _manual.addAll([
      DeviceCheckId.airplaneMode,
      DeviceCheckId.wifi,
      DeviceCheckId.bluetooth,
    ]);
  }

  DeviceCheckProjection({
    required ConnectionObservation? observation,
    required ConnectionSupport support,
    ConnectionSetting? phonePasscode,
    bool phonePasscodePending = false,
    bool observationPending = false,
    bool setup = false,
  }) {
    void toggle(
      DeviceCheckId id,
      ConnectionSetting? value, {
      bool pending = false,
    }) {
      if (pending) {
        _observed.add((id: id, value: DeviceCheckValue.pending));
        return;
      }
      switch (value) {
        case ConnectionSetting.on:
          _observed.add((id: id, value: DeviceCheckValue.on));
        case ConnectionSetting.off:
          _observed.add((id: id, value: DeviceCheckValue.off));
        case ConnectionSetting.unknown || null:
          _manual.add(id);
      }
    }

    if (phonePasscode != null) {
      toggle(
        DeviceCheckId.phonePasscode,
        phonePasscode,
        pending: phonePasscodePending,
      );
    }
    final actual = observation?.support ?? support;
    if (actual == ConnectionSupport.iosPath) {
      switch (observationPending ? null : observation?.networkStatus) {
        case NetworkConnectionStatus.detected:
          _observed.add((
            id: DeviceCheckId.networkPath,
            value: DeviceCheckValue.detected,
          ));
        case NetworkConnectionStatus.notDetected:
          _observed.add((
            id: DeviceCheckId.networkPath,
            value: DeviceCheckValue.notDetected,
          ));
        case NetworkConnectionStatus.unknown || null:
          if (observationPending) {
            _observed.add((
              id: DeviceCheckId.networkPath,
              value: DeviceCheckValue.pending,
            ));
          } else {
            _manual.add(DeviceCheckId.networkPath);
          }
      }
    }
    // Android observes these individual settings, never all network paths.
    final settings = actual == ConnectionSupport.observed ? observation : null;
    final settingsPending =
        actual == ConnectionSupport.observed && observationPending;
    toggle(
      DeviceCheckId.airplaneMode,
      settings?.airplaneMode,
      pending: settingsPending,
    );
    toggle(DeviceCheckId.wifi, settings?.wifi, pending: settingsPending);
    toggle(
      DeviceCheckId.bluetooth,
      settings?.bluetooth,
      pending: settingsPending,
    );
    toggle(
      DeviceCheckId.locationServices,
      actual == ConnectionSupport.staticOnly
          ? null
          : observation?.locationServices,
      pending: actual != ConnectionSupport.staticOnly && observationPending,
    );
    if (setup) {
      _manual.addAll([DeviceCheckId.systemUpdate, DeviceCheckId.paper]);
    }
  }

  final _observed = <ObservedDeviceCheck>[];
  final _manual = <DeviceCheckId>[];
  List<ObservedDeviceCheck> get observed => List.unmodifiable(_observed);
  List<DeviceCheckId> get manual => List.unmodifiable(_manual);
  bool get allChecksSafe =>
      _manual.isEmpty &&
      _observed.isNotEmpty &&
      _observed.every(deviceCheckIsSafe);
  bool get pending =>
      _observed.any((fact) => fact.value == DeviceCheckValue.pending);
}
