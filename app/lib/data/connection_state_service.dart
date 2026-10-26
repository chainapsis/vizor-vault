import 'package:flutter/foundation.dart';

import 'native_service.dart';

enum ConnectionSupport { observed, staticOnly }

enum ConnectionSetting { on, off, unknown }

enum UsbDebuggingSetting { on, unknown }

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

  String? get warning {
    if (support != ConnectionSupport.observed) return null;
    final causes = [
      if (airplaneMode == ConnectionSetting.off) 'Airplane Mode is off.',
      if (wifi == ConnectionSetting.on) 'Wi-Fi is on.',
      if (bluetooth == ConnectionSetting.on) 'Bluetooth is on.',
      if (usbDebugging == UsbDebuggingSetting.on) 'USB debugging is on.',
      if ([airplaneMode, wifi, bluetooth].contains(ConnectionSetting.unknown))
        'Some connection settings could not be checked.',
    ];
    return causes.isEmpty ? null : causes.join(' ');
  }
}

abstract interface class ConnectionStateService {
  ConnectionSupport get support;
  Future<ConnectionObservation> read();
  Future<void> openSettings();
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
  Future<void> openSettings() async {
    if (support != ConnectionSupport.observed) {
      throw const NativeFailure('connection_settings_unavailable');
    }
    final result = await PlatformNativeService.channel.invokeMethod<Object?>(
      'openConnectionSettings',
      const {'version': 1},
    );
    if (result != null) {
      throw const NativeFailure('invalid_connection_observation');
    }
  }
}
