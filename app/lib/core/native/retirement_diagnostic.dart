/// One removal attempt's fixed failure phase and optional raw numeric status.
/// No provider messages, wallet data or expanded fields enter support details.
final class RetirementDiagnostic {
  const RetirementDiagnostic._(this.phase, this.osStatus, this.nativeStatus);

  static const phases = {
    'retirement-admission',
    'retirement-session-reset',
    'retirement-witness-preparation',
    'retirement-witness-check',
    'retirement-keychain-presence',
    'retirement-keychain-delete',
    'retirement-keychain-absence',
    'retirement-witness-removal',
    'retirement-witness-absence',
    'retirement-witness-close',
    'retirement-viewing-invalidate',
    'retirement-final-inventory',
    'retirement-network-reset',
    'retirement-confirmation',
    'retirement-mutation',
    'retirement-presentation',
    'retirement-dismissal',
    'retirement-presentation-clear',
    'retirement-cancel-presentation',
    'retirement-cancel-permit',
    'retirement-cancel-requested',
    'retirement-cancel-inactive',
    'retirement-cancel-background',
    'retirement-cancel-attachment',
    'retirement-cancel-window',
    'retirement-cancel-disappearance',
    'retirement-cancel-capture',
    'retirement-cancel-activation-expired',
  };
  static const _keychainPhases = {
    'retirement-keychain-presence',
    'retirement-keychain-delete',
    'retirement-keychain-absence',
    'retirement-final-inventory',
  };
  static const _nativePhases = {
    'retirement-viewing-invalidate',
    'retirement-network-reset',
  };

  static RetirementDiagnostic? tryParse(Object? source) {
    if (source is! Map ||
        source.length < 2 ||
        source.length > 3 ||
        !source.keys.every(
          const {'version', 'phase', 'osStatus', 'nativeStatus'}.contains,
        ) ||
        source['version'] is! int ||
        source['version'] != 1 ||
        source['phase'] is! String ||
        !phases.contains(source['phase'])) {
      return null;
    }
    final phase = source['phase'] as String;
    final osStatus = source['osStatus'];
    final nativeStatus = source['nativeStatus'];
    if (source.containsKey('osStatus') &&
        (!_keychainPhases.contains(phase) ||
            osStatus is! int ||
            osStatus < -2147483648 ||
            osStatus > 2147483647)) {
      return null;
    }
    if (source.containsKey('nativeStatus') &&
        (!_nativePhases.contains(phase) ||
            nativeStatus is! int ||
            nativeStatus < 0 ||
            nativeStatus > 4294967295)) {
      return null;
    }
    return RetirementDiagnostic._(
      phase,
      osStatus as int?,
      nativeStatus as int?,
    );
  }

  final String phase;
  final int? osStatus;
  final int? nativeStatus;
}
