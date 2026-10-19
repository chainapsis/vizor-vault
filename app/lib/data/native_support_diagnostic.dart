/// Fixed, non-secret failure context supplied by a native platform bridge.
/// Provider messages and arbitrary fields are never accepted.
final class NativeSupportDiagnostic {
  const NativeSupportDiagnostic._(this.phase, this.reason);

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
    'capture-unsafe',
    'capture-unknown',
    'capture-detected',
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
    const keys = {'version', 'phase', 'reason'};
    if (source is! Map ||
        source.length != keys.length ||
        !source.keys.every(keys.contains) ||
        source['version'] is! int ||
        source['version'] != 1 ||
        source['phase'] is! String ||
        !phases.contains(source['phase']) ||
        source['reason'] is! String ||
        !reasons.contains(source['reason'])) {
      throw const FormatException('Invalid native support diagnostic.');
    }
    return NativeSupportDiagnostic._(
      source['phase'] as String,
      source['reason'] as String,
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
}
