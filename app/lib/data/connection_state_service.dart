import 'package:flutter/foundation.dart';

import 'native_service.dart';

enum ConnectionSupport { observed, staticOnly }

enum ConnectionSetting { on, off, unknown }

enum ConnectionSettingsTarget {
  connections,
  airplane,
  wifi,
  bluetooth,
  cellular,
}

enum UsbDebuggingSetting { on, unknown }

enum ConnectionWarningCause {
  airplaneModeOff,
  wifiOn,
  bluetoothOn,
  usbDebuggingOn,
  settingsUnknown,
}

final class ConnectionObservation {
  const ConnectionObservation({
    required this.support,
    required this.airplaneMode,
    required this.wifi,
    required this.bluetooth,
    required this.usbDebugging,
  });

  const ConnectionObservation.unknown(this.support)
    : airplaneMode = ConnectionSetting.unknown,
      wifi = ConnectionSetting.unknown,
      bluetooth = ConnectionSetting.unknown,
      usbDebugging = UsbDebuggingSetting.unknown;

  final ConnectionSupport support;
  final ConnectionSetting airplaneMode;
  final ConnectionSetting wifi;
  final ConnectionSetting bluetooth;
  final UsbDebuggingSetting usbDebugging;

  // No mobile-data API or network permission: only airplane-on proves this off.
  ConnectionSetting get cellular => airplaneMode == ConnectionSetting.on
      ? ConnectionSetting.off
      : ConnectionSetting.unknown;

  factory ConnectionObservation.fromNative(Object? value) {
    const keys = {
      'version',
      'support',
      'airplaneMode',
      'wifi',
      'bluetooth',
      'usbDebugging',
    };
    if (value is! Map ||
        value.length != keys.length ||
        !value.keys.toSet().containsAll(keys) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['support'] != 'observed') {
      throw const NativeFailure('invalid_connection_observation');
    }
    ConnectionSetting setting(String key) => switch (value[key]) {
      'on' => ConnectionSetting.on,
      'off' => ConnectionSetting.off,
      'unknown' => ConnectionSetting.unknown,
      _ => throw const NativeFailure('invalid_connection_observation'),
    };
    return ConnectionObservation(
      support: ConnectionSupport.observed,
      airplaneMode: setting('airplaneMode'),
      wifi: setting('wifi'),
      bluetooth: setting('bluetooth'),
      usbDebugging: switch (value['usbDebugging']) {
        'on' => UsbDebuggingSetting.on,
        'unknown' => UsbDebuggingSetting.unknown,
        _ => throw const NativeFailure('invalid_connection_observation'),
      },
    );
  }

  Set<ConnectionWarningCause> get warningCauses {
    if (support != ConnectionSupport.observed) return const {};
    return Set.unmodifiable({
      if (airplaneMode == ConnectionSetting.off)
        ConnectionWarningCause.airplaneModeOff,
      if (wifi == ConnectionSetting.on) ConnectionWarningCause.wifiOn,
      if (bluetooth == ConnectionSetting.on) ConnectionWarningCause.bluetoothOn,
      if (usbDebugging == UsbDebuggingSetting.on)
        ConnectionWarningCause.usbDebuggingOn,
      if ([airplaneMode, wifi, bluetooth].contains(ConnectionSetting.unknown))
        ConnectionWarningCause.settingsUnknown,
    });
  }
}

abstract interface class ConnectionStateService {
  ConnectionSupport get support;
  Future<ConnectionObservation> read();
  Future<void> openSettings({
    ConnectionSettingsTarget target = ConnectionSettingsTarget.connections,
  });
}

final class PlatformConnectionStateService implements ConnectionStateService {
  const PlatformConnectionStateService({this.platform});
  final TargetPlatform? platform;

  @override
  ConnectionSupport get support =>
      (platform ?? defaultTargetPlatform) == TargetPlatform.android
      ? ConnectionSupport.observed
      : ConnectionSupport.staticOnly;

  @override
  Future<ConnectionObservation> read() async {
    if (support == ConnectionSupport.staticOnly) {
      return const ConnectionObservation.unknown(ConnectionSupport.staticOnly);
    }
    return ConnectionObservation.fromNative(
      await PlatformNativeService.channel.invokeMethod<Object?>(
        'readConnectionSettings',
        const {'version': 1},
      ),
    );
  }

  @override
  Future<void> openSettings({
    ConnectionSettingsTarget target = ConnectionSettingsTarget.connections,
  }) async {
    if (support != ConnectionSupport.observed) {
      throw const NativeFailure('connection_settings_unavailable');
    }
    final result = await PlatformNativeService.channel.invokeMethod<Object?>(
      'openConnectionSettings',
      {'version': 1, 'target': target.name},
    );
    if (result != null) {
      throw const NativeFailure('invalid_connection_observation');
    }
  }
}
