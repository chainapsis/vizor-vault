import '../../../core/native/native_client.dart';
import '../../../core/wallet/wallet_selection_controller.dart';

enum SecurityEventKind {
  created(1, 'Vault created'),
  restored(2, 'Vault restored'),
  signed(3, 'Signed request'),
  network(4, 'Network detected'),
  ignored(5, 'Online warning ignored'),
  settings(6, 'Security settings changed'),
  phraseViewed(7, 'Recovery phrase viewed'),
  failedUnlock(8, 'Wrong PIN or password entered');

  const SecurityEventKind(this.tag, this.label);
  final int tag;
  final String label;
  bool get warning =>
      this == network || this == ignored || this == failedUnlock;

  /// Only these can be requested from Flutter; native records the rest itself.
  bool get signal => this == network || this == ignored;
}

/// One log row: a local calendar day and how many times the event happened in a row.
final class SecurityLogEvent {
  const SecurityLogEvent(this.kind, this.day, this.count);
  final SecurityEventKind kind;

  /// Days since 1970-01-01 in the device's local calendar.
  final int day;
  final int count;

  /// The calendar date of [day], with no time of day.
  DateTime get date => DateTime.utc(1970).add(Duration(days: day));
}

abstract interface class SecurityLogClient {
  Future<List<SecurityLogEvent>> read(String session);
  Future<void> recordSignal(String session, SecurityEventKind kind);
}

/// Native owns persistence and selection/hidden-context admission; Rust owns the row policy.
final class PlatformSecurityLogClient implements SecurityLogClient {
  const PlatformSecurityLogClient();
  static const capacity = 20;

  /// 9999-12-31 as an epoch day, the bound Rust enforces.
  static const maximumDay = 2932896;

  @override
  Future<List<SecurityLogEvent>> read(String session) async {
    WalletSelectionController.parse(session);
    final value = await PlatformCapabilityClient.channel.invokeMethod<Object?>(
      'securityLogRead',
      {'version': 1, 'session': session},
    );
    return parse(value, session);
  }

  /// Validates a native read reply; anything unexpected is a failure, never an empty log.
  static List<SecurityLogEvent> parse(Object? value, String session) {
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
            entry.length != 3 ||
            entry['kind'] is! int ||
            entry['day'] is! int ||
            entry['count'] is! int ||
            (entry['day'] as int) < 0 ||
            (entry['day'] as int) > maximumDay ||
            (entry['count'] as int) < 1 ||
            (entry['count'] as int) > 255) {
          throw const NativeFailure('invalid_security_log');
        }
        final kind = SecurityEventKind.values
            .where((k) => k.tag == entry['kind'])
            .firstOrNull;
        if (kind == null) throw const NativeFailure('invalid_security_log');
        return SecurityLogEvent(
          kind,
          entry['day'] as int,
          entry['count'] as int,
        );
      }),
    );
  }

  @override
  Future<void> recordSignal(String session, SecurityEventKind kind) async {
    WalletSelectionController.parse(session);
    // Protected-action events originate at native successful completion only.
    if (!kind.signal) throw const NativeFailure('invalid_security_log');
    await PlatformCapabilityClient.channel.invokeMethod<void>(
      'securityLogRecordSignal',
      {'version': 1, 'session': session, 'kind': kind.tag},
    );
  }
}
