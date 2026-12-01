/// Fixed, non-secret failure context supplied by a native platform bridge.
/// Provider messages and arbitrary fields are never accepted.
final class NativeSupportDiagnostic {
  const NativeSupportDiagnostic._(
    this.phase,
    this.reason,
    this.osStatus,
    this.nativeStatus,
    this.keystoreStatus,
  );

  static const phases = {
    'protected-precheck',
    'protected-read',
    'protected-postcheck',
    'protected-attributes',
    'protected-payload',
    'phrase-derive',
    'phrase-presentation',
    'phrase-auth-handoff',
    'phrase-waiting-display',
    'phrase-render',
    'inventory',
    'viewing-begin',
    'viewing-derive',
    'viewing-install',
    'viewing-cleanup',
    'signing-protected-read',
    'signing-custody-validate',
    'signing-network-status',
    'signing-round-approve',
    'signing-round-finish',
    'signing-response-handle',
    'signing-round-redisplay',
    'signing-metadata-match',
    'signing-round-match',
    'signing-lifetime',
    'signing-admission',
    'signing-response-frame-0',
    'android-encrypt-init',
    'android-encrypt-aad',
    'android-encrypt-final',
    'android-decrypt-init',
    'android-decrypt-aad',
    'android-decrypt-final',
  };

  static const _nativeStatusPhases = {
    'signing-custody-validate',
    'signing-network-status',
    'signing-round-approve',
    'signing-round-finish',
    'signing-response-handle',
    'signing-round-redisplay',
    'signing-metadata-match',
    'signing-round-match',
    'signing-lifetime',
    'signing-admission',
    'signing-response-frame-0',
  };

  static const _keystoreStatusPhases = {
    'android-encrypt-init',
    'android-encrypt-aad',
    'android-encrypt-final',
    'android-decrypt-init',
    'android-decrypt-aad',
    'android-decrypt-final',
  };

  static const _signingReasons = {
    'cancelled',
    'auth-failed',
    'interaction-not-allowed',
    'not-available',
    'item-not-found',
    'decode',
    'missing-entitlement',
    'invalid-parameter',
    'unexpected-keychain',
    'expired',
    'denied',
    'unavailable',
    'missing',
    'corrupt',
    'network-mismatch',
    'native',
    'storage',
    'inactive',
    'busy',
    'invalid-input',
    'IOS-A00',
    'IOS-A01',
    'IOS-A02',
    'IOS-A03',
    'IOS-A04',
    'IOS-A05',
    'IOS-A06',
    'IOS-A07',
  };

  static const _androidReasons = {
    'cancelled',
    'expired',
    'denied',
    'unavailable',
    'missing',
    'corrupt',
    'storage',
    'inactive',
    'busy',
    'invalid-input',
    'auth-failed',
    'keystore',
    'user-not-authenticated',
    'invalid-key',
    'authentication-tag',
    'crypto',
  };

  static const reasons = {
    'cancelled',
    'auth-failed',
    'interaction-not-allowed',
    'not-available',
    'item-not-found',
    'decode',
    'missing-entitlement',
    'invalid-parameter',
    'unexpected-keychain',
    'expired',
    'denied',
    'unavailable',
    'missing',
    'corrupt',
    'network-mismatch',
    'native',
    'storage',
    'inactive',
    'busy',
    'invalid-input',
    'keystore',
    'user-not-authenticated',
    'invalid-key',
    'authentication-tag',
    'crypto',
    'capture-unsafe',
    'capture-unknown',
    'capture-detected',
    'recovery-screenshot-exposure',
    'app-inactive',
    'scene-inactive',
    'handoff-missing',
    'view-detached',
    'viewing-absent',
    'viewing-pending',
    'viewing-internal',
    'IOS-A00',
    'IOS-A01',
    'IOS-A02',
    'IOS-A03',
    'IOS-A04',
    'IOS-A05',
    'IOS-A06',
    'IOS-A07',
  };

  factory NativeSupportDiagnostic.fromNative(Object? source) {
    const keys = {
      'version',
      'phase',
      'reason',
      'osStatus',
      'nativeStatus',
      'keystoreStatus',
    };
    if (source is! Map ||
        source.length < 3 ||
        source.length > 4 ||
        !source.keys.every(keys.contains) ||
        source['version'] is! int ||
        source['version'] != 1 ||
        source['phase'] is! String ||
        !phases.contains(source['phase']) ||
        source['reason'] is! String ||
        !reasons.contains(source['reason'])) {
      throw const FormatException('Invalid native support diagnostic.');
    }
    final phase = source['phase'] as String;
    final osStatus = source['osStatus'];
    final nativeStatus = source['nativeStatus'];
    final keystoreStatus = source['keystoreStatus'];
    final hasOsStatus = source.containsKey('osStatus');
    final hasNativeStatus = source.containsKey('nativeStatus');
    final hasKeystoreStatus = source.containsKey('keystoreStatus');
    final reason = source['reason'] as String;
    if ((phase.startsWith('signing-') && !_signingReasons.contains(reason)) ||
        (_keystoreStatusPhases.contains(phase) &&
            !_androidReasons.contains(reason)) ||
        (hasOsStatus && phase != 'signing-protected-read') ||
        (hasNativeStatus && !_nativeStatusPhases.contains(phase)) ||
        (hasKeystoreStatus && !_keystoreStatusPhases.contains(phase)) ||
        (_keystoreStatusPhases.contains(phase) &&
            (hasOsStatus || hasNativeStatus)) ||
        (hasOsStatus &&
            (osStatus is! int ||
                osStatus < -2147483648 ||
                osStatus > 2147483647)) ||
        (hasNativeStatus &&
            (nativeStatus is! int ||
                nativeStatus < 0 ||
                nativeStatus > 4294967295)) ||
        (hasKeystoreStatus &&
            (keystoreStatus is! int ||
                keystoreStatus < 0 ||
                keystoreStatus > 2147483647))) {
      throw const FormatException('Invalid native support diagnostic.');
    }
    return NativeSupportDiagnostic._(
      phase,
      reason,
      osStatus as int?,
      nativeStatus as int?,
      keystoreStatus as int?,
    );
  }

  static NativeSupportDiagnostic? tryParse(Object? source) {
    if (source == null) return null;
    try {
      return NativeSupportDiagnostic.fromNative(source);
    } on FormatException {
      return null;
    }
  }

  final String phase;
  final String reason;
  final int? osStatus;
  final int? nativeStatus;
  final int? keystoreStatus;
}
