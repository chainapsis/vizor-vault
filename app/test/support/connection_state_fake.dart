import 'package:vault/data/connection_state_service.dart';

const quietConnections = ConnectionObservation(
  support: ConnectionSupport.observed,
  airplaneMode: ConnectionSetting.on,
  wifi: ConnectionSetting.off,
  bluetooth: ConnectionSetting.off,
  usbDebugging: UsbDebuggingSetting.unknown,
);

class ConnectionFake implements ConnectionStateService {
  @override
  ConnectionSupport support = ConnectionSupport.observed;
  ConnectionObservation result = quietConnections;
  Future<ConnectionObservation> Function()? onRead;
  Future<void> Function()? onOpen;
  int reads = 0;
  int opens = 0;
  final targets = <ConnectionSettingsTarget>[];
  @override
  Future<ConnectionObservation> read() async {
    reads++;
    return onRead == null ? result : await onRead!();
  }

  @override
  Future<void> openSettings({
    ConnectionSettingsTarget target = ConnectionSettingsTarget.connections,
  }) async {
    opens++;
    targets.add(target);
    await onOpen?.call();
  }
}
