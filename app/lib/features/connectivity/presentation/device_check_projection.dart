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

enum DeviceCheckValue { on, off, detected, notDetected }

typedef ObservedDeviceCheck = ({DeviceCheckId id, DeviceCheckValue value});

bool deviceCheckIsSafe(ObservedDeviceCheck fact) => switch (fact.id) {
  DeviceCheckId.phonePasscode ||
  DeviceCheckId.airplaneMode => fact.value == DeviceCheckValue.on,
  _ =>
    fact.value == DeviceCheckValue.off ||
        fact.value == DeviceCheckValue.notDetected,
};

final class DeviceCheckProjection {
  DeviceCheckProjection({
    required ConnectionObservation? observation,
    required ConnectionSupport support,
    ConnectionSetting? phonePasscode,
    bool setup = false,
  }) {
    void toggle(DeviceCheckId id, ConnectionSetting? value) {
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
      toggle(DeviceCheckId.phonePasscode, phonePasscode);
    }
    final actual = observation?.support ?? support;
    if (actual == ConnectionSupport.iosPath) {
      switch (observation?.networkStatus) {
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
          _manual.add(DeviceCheckId.networkPath);
      }
    }
    // Android observes these individual settings, never all network paths.
    final settings = actual == ConnectionSupport.observed ? observation : null;
    toggle(DeviceCheckId.airplaneMode, settings?.airplaneMode);
    toggle(DeviceCheckId.wifi, settings?.wifi);
    toggle(DeviceCheckId.bluetooth, settings?.bluetooth);
    toggle(
      DeviceCheckId.locationServices,
      actual == ConnectionSupport.staticOnly
          ? null
          : observation?.locationServices,
    );
    if (setup) {
      _manual.addAll([DeviceCheckId.systemUpdate, DeviceCheckId.paper]);
    }
  }

  final _observed = <ObservedDeviceCheck>[];
  final _manual = <DeviceCheckId>[];
  List<ObservedDeviceCheck> get observed => List.unmodifiable(_observed);
  List<DeviceCheckId> get manual => List.unmodifiable(_manual);
}
