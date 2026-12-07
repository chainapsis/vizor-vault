import '../../../core/native/native_client.dart';
import '../../../core/wallet/wallet_selection_controller.dart';

enum SecurityEventKind {
  created(1, 'Vault created'),
  restored(2, 'Vault restored'),
  signed(3, 'Signed request'),
  wifi(4, 'Network detected (Wi-Fi)'),
  bluetooth(5, 'Network detected (Bluetooth)'),
  cellular(6, 'Network detected (cellular)'),
  network(7, 'Network detected'),
  ignored(8, 'Online warning ignored'),
  settings(9, 'Settings changed'),
  sharedKeys(10, 'Shared public keys');

  const SecurityEventKind(this.tag, this.label);
  final int tag;
  final String label;
  bool get warning => tag >= 4 && tag <= 8;
}

final class SecurityLogEvent {
  const SecurityLogEvent(this.kind, this.timestamp);
  final SecurityEventKind kind;
  final DateTime timestamp;
}

abstract interface class SecurityLogClient {
  Future<List<SecurityLogEvent>> read(String session);
  Future<void> recordSignal(String session, SecurityEventKind kind);
}

/// Native owns persistence, timestamps and selection/hidden-context admission.
final class PlatformSecurityLogClient implements SecurityLogClient {
  const PlatformSecurityLogClient();
  static const capacity = 20;

  @override
  Future<List<SecurityLogEvent>> read(String session) async {
    WalletSelectionController.parse(session);
    final value = await PlatformCapabilityClient.channel.invokeMethod<Object?>(
      'securityLogRead',
      {'version': 1, 'session': session},
    );
    if (value is! Map ||
        value.length != 3 ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['session'] != session ||
        value['events'] is! List ||
        (value['events'] as List).length > capacity) {
      throw const NativeFailure('invalid_security_log');
    }
    return List.unmodifiable(
      (value['events'] as List).map((entry) {
        if (entry is! Map ||
            entry.length != 2 ||
            entry['kind'] is! int ||
            entry['timestamp'] is! int ||
            (entry['timestamp'] as int) < 0 ||
            (entry['timestamp'] as int) > 8640000000000000) {
          throw const NativeFailure('invalid_security_log');
        }
        final kind = SecurityEventKind.values
            .where((k) => k.tag == entry['kind'])
            .firstOrNull;
        if (kind == null) throw const NativeFailure('invalid_security_log');
        return SecurityLogEvent(
          kind,
          DateTime.fromMillisecondsSinceEpoch(
            entry['timestamp'] as int,
            isUtc: true,
          ),
        );
      }),
    );
  }

  @override
  Future<void> recordSignal(String session, SecurityEventKind kind) async {
    WalletSelectionController.parse(session);
    // Protected-action events originate at native successful completion only.
    if (!kind.warning) throw const NativeFailure('invalid_security_log');
    await PlatformCapabilityClient.channel.invokeMethod<void>(
      'securityLogRecordSignal',
      {'version': 1, 'session': session, 'kind': kind.tag},
    );
  }
}
