import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;

import '../../../core/native/native_client.dart';
import '../../../core/native/privacy_event_client.dart';

enum ConnectionSupport { observed, iosPath, staticOnly }

enum NetworkConnectionStatus { detected, notDetected, unknown }

enum ConnectionInterface { wifi, cellular, wired, other }

enum ConnectionSetting { on, off, unknown }

enum ConnectionSettingsTarget {
  connections,
  airplane,
  wifi,
  bluetooth,
  cellular,
  location,
}

enum UsbDebuggingSetting { on, unknown }

enum ConnectionWarningCause {
  networkDetected,
  airplaneModeOff,
  wifiOn,
  bluetoothOn,
  locationServicesOn,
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
    this.locationServices = ConnectionSetting.unknown,
  }) : networkStatus = NetworkConnectionStatus.unknown,
       interfaces = const {};

  const ConnectionObservation.networkPath(
    this.networkStatus, [
    this.interfaces = const {},
    this.locationServices = ConnectionSetting.unknown,
  ]) : support = ConnectionSupport.iosPath,
       airplaneMode = ConnectionSetting.unknown,
       wifi = ConnectionSetting.unknown,
       bluetooth = ConnectionSetting.unknown,
       usbDebugging = UsbDebuggingSetting.unknown;

  const ConnectionObservation.unknown(ConnectionSupport support)
    : this(
        support: support,
        airplaneMode: ConnectionSetting.unknown,
        wifi: ConnectionSetting.unknown,
        bluetooth: ConnectionSetting.unknown,
        usbDebugging: UsbDebuggingSetting.unknown,
      );

  final ConnectionSupport support;
  final NetworkConnectionStatus networkStatus;
  final Set<ConnectionInterface> interfaces;
  final ConnectionSetting airplaneMode;
  final ConnectionSetting wifi;
  final ConnectionSetting bluetooth;
  final ConnectionSetting locationServices;
  final UsbDebuggingSetting usbDebugging;

  // Neither adapter observes the cellular-data switch.
  ConnectionSetting get cellular => ConnectionSetting.unknown;

  static ConnectionSetting _setting(Object? value) => switch (value) {
    'on' => ConnectionSetting.on,
    'off' => ConnectionSetting.off,
    'unknown' => ConnectionSetting.unknown,
    _ => throw const NativeFailure('invalid_connection_observation'),
  };

  factory ConnectionObservation.fromNative(Object? value) {
    const keys = {
      'version',
      'support',
      'airplaneMode',
      'wifi',
      'bluetooth',
      'usbDebugging',
      'locationServices',
    };
    if (value is! Map ||
        value.length != keys.length ||
        !value.keys.toSet().containsAll(keys) ||
        value['version'] is! int ||
        value['version'] != 2 ||
        value['support'] != 'observed') {
      throw const NativeFailure('invalid_connection_observation');
    }
    return ConnectionObservation(
      support: ConnectionSupport.observed,
      airplaneMode: _setting(value['airplaneMode']),
      wifi: _setting(value['wifi']),
      bluetooth: _setting(value['bluetooth']),
      locationServices: _setting(value['locationServices']),
      usbDebugging: switch (value['usbDebugging']) {
        'on' => UsbDebuggingSetting.on,
        'unknown' => UsbDebuggingSetting.unknown,
        _ => throw const NativeFailure('invalid_connection_observation'),
      },
    );
  }

  factory ConnectionObservation.fromIosPath(
    Object? value, {
    required int generation,
  }) {
    const keys = {
      'version',
      'generation',
      'status',
      'interfaces',
      'locationServices',
    };
    const invalid = NativeFailure('invalid_connection_observation');
    if (value is! Map ||
        value.length != keys.length ||
        !value.keys.every(keys.contains) ||
        value['version'] is! int ||
        value['version'] != 2 ||
        generation <= 0 ||
        value['generation'] is! int ||
        value['generation'] != generation) {
      throw invalid;
    }
    final status = switch (value['status']) {
      'detected' => NetworkConnectionStatus.detected,
      'notDetected' => NetworkConnectionStatus.notDetected,
      'unknown' => NetworkConnectionStatus.unknown,
      _ => throw invalid,
    };
    final raw = value['interfaces'];
    if (raw is! List ||
        raw.length > ConnectionInterface.values.length ||
        (status != NetworkConnectionStatus.detected && raw.isNotEmpty)) {
      throw invalid;
    }
    final types = <ConnectionInterface>{};
    for (final type in raw) {
      final parsed = switch (type) {
        'wifi' => ConnectionInterface.wifi,
        'cellular' => ConnectionInterface.cellular,
        'wired' => ConnectionInterface.wired,
        'other' => ConnectionInterface.other,
        _ => throw invalid,
      };
      if (!types.add(parsed)) throw invalid;
    }
    return ConnectionObservation.networkPath(
      status,
      Set.unmodifiable(types),
      _setting(value['locationServices']),
    );
  }

  /// Active settings and paths that can hold a new Home operation.
  Set<ConnectionWarningCause> get homeBlockingCauses => switch (support) {
    ConnectionSupport.observed => {
      if (airplaneMode == ConnectionSetting.off)
        ConnectionWarningCause.airplaneModeOff,
      if (wifi == ConnectionSetting.on) ConnectionWarningCause.wifiOn,
      if (bluetooth == ConnectionSetting.on) ConnectionWarningCause.bluetoothOn,
      if (locationServices == ConnectionSetting.on)
        ConnectionWarningCause.locationServicesOn,
    },
    ConnectionSupport.iosPath => {
      if (networkStatus == NetworkConnectionStatus.detected)
        ConnectionWarningCause.networkDetected,
      if (locationServices == ConnectionSetting.on)
        ConnectionWarningCause.locationServicesOn,
    },
    ConnectionSupport.staticOnly => const {},
  };

  Set<ConnectionWarningCause> get warningCauses {
    return Set.unmodifiable({
      if (networkStatus == NetworkConnectionStatus.detected)
        ConnectionWarningCause.networkDetected,
      if (airplaneMode == ConnectionSetting.off)
        ConnectionWarningCause.airplaneModeOff,
      if (wifi == ConnectionSetting.on) ConnectionWarningCause.wifiOn,
      if (bluetooth == ConnectionSetting.on) ConnectionWarningCause.bluetoothOn,
      if (locationServices == ConnectionSetting.on)
        ConnectionWarningCause.locationServicesOn,
      if (usbDebugging == UsbDebuggingSetting.on)
        ConnectionWarningCause.usbDebuggingOn,
      if (networkStatus == NetworkConnectionStatus.unknown ||
          airplaneMode == ConnectionSetting.unknown ||
          wifi == ConnectionSetting.unknown ||
          bluetooth == ConnectionSetting.unknown ||
          locationServices == ConnectionSetting.unknown ||
          usbDebugging == UsbDebuggingSetting.unknown)
        ConnectionWarningCause.settingsUnknown,
    });
  }
}

abstract interface class ConnectionStateClient {
  ConnectionSupport get support;
  Future<ConnectionObservation> read();
  Stream<ConnectionObservation> watchPath(int generation);
  Future<void> openSettings({
    ConnectionSettingsTarget target = ConnectionSettingsTarget.connections,
  });
}

final class PlatformConnectionStateClient implements ConnectionStateClient {
  const PlatformConnectionStateClient({this.platform});
  final TargetPlatform? platform;

  @override
  ConnectionSupport get support => switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.android => ConnectionSupport.observed,
    TargetPlatform.iOS => ConnectionSupport.iosPath,
    _ => ConnectionSupport.staticOnly,
  };

  @override
  Future<ConnectionObservation> read() async {
    if (support != ConnectionSupport.observed) {
      return ConnectionObservation.unknown(support);
    }
    return ConnectionObservation.fromNative(
      await PlatformCapabilityClient.channel.invokeMethod<Object?>(
        'readConnectionSettings',
        const {'version': 2},
      ),
    );
  }

  @override
  Stream<ConnectionObservation> watchPath(int generation) =>
      Stream.multi((out) {
        const channel = PlatformCapabilityClient.channel;
        final arguments = {'version': 2, 'generation': generation};
        bool cancelled = false;
        // A pushed change can reach Dart before the initial method reply.
        bool receivedChange = false;

        void publish(Object? data) {
          if (cancelled) return;
          try {
            out.addSync(
              ConnectionObservation.fromIosPath(data, generation: generation),
            );
          } on NativeFailure {
            out.addSync(
              const ConnectionObservation.unknown(ConnectionSupport.iosPath),
            );
          }
        }

        final updates = PlatformPrivacyEventClient
            .instance
            .connectionPathChanges
            .listen((data) {
              if (data is! Map || data['generation'] != generation) return;
              receivedChange = true;
              publish(data);
            });
        Future<void> start() async {
          try {
            final first = await channel.invokeMethod<Object?>(
              'startConnectionPath',
              arguments,
            );
            if (!receivedChange) publish(first);
          } catch (_) {
            if (!receivedChange) publish(null);
          }
        }

        out.onCancel = () async {
          cancelled = true;
          final detached = updates.cancel();
          try {
            await channel.invokeMethod<void>('stopConnectionPath', arguments);
          } on MissingPluginException {
            // The engine may already have detached its native channel.
          } on PlatformException {
            // Native scene retirement also cancels the monitor.
          } finally {
            await detached;
          }
        };
        unawaited(start());
      });

  @override
  Future<void> openSettings({
    ConnectionSettingsTarget target = ConnectionSettingsTarget.connections,
  }) async {
    if (support != ConnectionSupport.observed) {
      throw const NativeFailure('connection_settings_unavailable');
    }
    final result = await PlatformCapabilityClient.channel.invokeMethod<Object?>(
      'openConnectionSettings',
      {'version': 1, 'target': target.name},
    );
    if (result != null) {
      throw const NativeFailure('invalid_connection_observation');
    }
  }
}
