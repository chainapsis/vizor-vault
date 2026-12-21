import '../../../core/native/app_version_client.dart';
import '../../wallet/native/vault_client.dart';
import '../native/security_log_client.dart';

typedef SettingsPresentation = ({
  VaultUnlockSettings? unlock,
  VaultSigningSettings? signing,
  AppVersionMetadata? version,
  String? securityLogSession,
  List<SecurityLogEvent>? securityEvents,
});

/// Read-only display data. The caller owns the deadline and publication checks.
Future<SettingsPresentation> loadSettingsPresentation({
  required String? session,
  required Future<VaultUnlockSettings> Function() readUnlock,
  required Future<VaultSigningSettings> Function()? readSigning,
  required Future<List<SecurityLogEvent>> Function(String) readEvents,
}) async {
  Future<T?> read<T>(Future<T> Function() load) async {
    try {
      return await load();
    } catch (_) {
      return null;
    }
  }

  // Start all eligible reads before waiting for any one of them.
  final unlock = read(readUnlock);
  final signing = readSigning == null
      ? Future<VaultSigningSettings?>.value()
      : read(readSigning);
  final version = AppVersionClient().read();
  final events = session == null
      ? Future<List<SecurityLogEvent>?>.value()
      : read(() => readEvents(session));
  return (
    unlock: await unlock,
    signing: await signing,
    version: await version,
    securityLogSession: session,
    securityEvents: await events,
  );
}
