import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_support_diagnostic.dart';

void main() {
  test('accepts only fixed version one phase and reason values', () {
    expect(
      NativeSupportDiagnostic.phases,
      containsAll(const {
        'viewing-begin',
        'viewing-derive',
        'viewing-install',
        'viewing-cleanup',
      }),
    );
    expect(
      NativeSupportDiagnostic.reasons,
      containsAll(const {
        'auth-failed',
        'interaction-not-allowed',
        'not-available',
        'item-not-found',
        'decode',
        'missing-entitlement',
        'invalid-parameter',
        'unexpected-keychain',
      }),
    );
    for (final phase in NativeSupportDiagnostic.phases) {
      for (final reason in NativeSupportDiagnostic.reasons) {
        final parsed = NativeSupportDiagnostic.fromNative({
          'version': 1,
          'phase': phase,
          'reason': reason,
        });
        expect(parsed.phase, phase);
        expect(parsed.reason, reason);
      }
    }
  });

  test('rejects unknown expanded and mistyped diagnostics', () {
    for (final source in <Object?>[
      null,
      {},
      {'version': 2, 'phase': 'inventory', 'reason': 'unavailable'},
      {'version': true, 'phase': 'inventory', 'reason': 'unavailable'},
      {'version': 1.0, 'phase': 'inventory', 'reason': 'unavailable'},
      {'version': 1, 'phase': 'private-provider', 'reason': 'unavailable'},
      {'version': 1, 'phase': 'inventory', 'reason': 'private-provider'},
      {
        'version': 1,
        'phase': 'protected-read',
        'reason': 'errSecMissingEntitlement',
      },
      {'version': 1, 'phase': true, 'reason': 'unavailable'},
      {'version': 1, 'phase': 'inventory', 'reason': false},
      {
        'version': 1,
        'phase': 'inventory',
        'reason': 'unavailable',
        'message': 'provider-private body',
      },
    ]) {
      expect(
        () => NativeSupportDiagnostic.fromNative(source),
        throwsFormatException,
      );
      expect(NativeSupportDiagnostic.tryParse(source), isNull);
    }
  });
}
