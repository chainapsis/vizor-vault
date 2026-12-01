import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';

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
    for (final phase in NativeSupportDiagnostic.phases.where(
      (phase) => !phase.startsWith('signing-') && !phase.startsWith('android-'),
    )) {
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

  test('preserves the fixed phrase screenshot exposure diagnostic', () {
    final diagnostic = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'phrase-presentation',
      'reason': 'recovery-screenshot-exposure',
    });
    expect(diagnostic.reason, 'recovery-screenshot-exposure');
    for (final invalid in [
      {
        'version': 1,
        'phase': 'phrase-presentation',
        'reason': 'untrusted-provider-text',
      },
      {
        'version': 1,
        'phase': 'signing-admission',
        'reason': 'recovery-screenshot-exposure',
      },
    ]) {
      expect(NativeSupportDiagnostic.tryParse(invalid), isNull);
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

  test('accepts only optional phase-bound signing numeric status fields', () {
    expect(
      NativeSupportDiagnostic.phases,
      containsAll(const {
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
      }),
    );
    final keychain = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'signing-protected-read',
      'reason': 'auth-failed',
      'osStatus': -25293,
    });
    expect(keychain.osStatus, -25293);
    expect(keychain.nativeStatus, isNull);

    final protectedFailureWithoutStatus = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'signing-protected-read',
      'reason': 'corrupt',
    });
    expect(protectedFailureWithoutStatus.osStatus, isNull);
    expect(protectedFailureWithoutStatus.nativeStatus, isNull);

    for (var index = 0; index <= 7; index++) {
      final reason = 'IOS-A0$index';
      final attributeFailureWithoutStatus = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'signing-admission',
        'reason': reason,
      });
      expect(attributeFailureWithoutStatus.reason, reason);
      expect(attributeFailureWithoutStatus.osStatus, isNull);
      expect(attributeFailureWithoutStatus.nativeStatus, isNull);
    }

    final finishWithoutStatus = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'signing-round-finish',
      'reason': 'native',
    });
    expect(finishWithoutStatus.nativeStatus, isNull);

    final finish = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'signing-round-finish',
      'reason': 'native',
      'nativeStatus': 10,
    });
    expect(finish.nativeStatus, 10);
    expect(finish.osStatus, isNull);

    final statusZeroGuard = NativeSupportDiagnostic.fromNative({
      'version': 1,
      'phase': 'signing-response-handle',
      'reason': 'native',
      'nativeStatus': 0,
    });
    expect(statusZeroGuard.nativeStatus, 0);

    for (final invalid in <Object?>[
      {
        'version': 1,
        'phase': 'inventory',
        'reason': 'unavailable',
        'nativeStatus': 9,
      },
      {
        'version': 1,
        'phase': 'signing-round-finish',
        'reason': 'native',
        'osStatus': -25293,
      },
      {
        'version': 1,
        'phase': 'signing-protected-read',
        'reason': 'auth-failed',
        'nativeStatus': 8,
      },
      {
        'version': 1,
        'phase': 'signing-admission',
        'reason': 'IOS-A03',
        'osStatus': -25293,
      },
      {'version': 1, 'phase': 'signing-admission', 'reason': 'IOS-A08'},
      {
        'version': 1,
        'phase': 'signing-round-finish',
        'reason': 'native',
        'nativeStatus': -1,
      },
      {
        'version': 1,
        'phase': 'signing-round-finish',
        'reason': 'native',
        'nativeStatus': 4294967296,
      },
      {
        'version': 1,
        'phase': 'signing-protected-read',
        'reason': 'auth-failed',
        'osStatus': 2147483648,
      },
      {
        'version': 1,
        'phase': 'signing-round-finish',
        'reason': 'native',
        'nativeStatus': 8,
        'osStatus': -25293,
      },
      {
        'version': 1,
        'phase': 'signing-round-finish',
        'reason': 'crypto',
        'nativeStatus': 8,
      },
    ]) {
      expect(NativeSupportDiagnostic.tryParse(invalid), isNull);
    }
  });

  test('accepts only bounded optional Android Keystore status fields', () {
    const androidPhases = {
      'android-encrypt-init',
      'android-encrypt-aad',
      'android-encrypt-final',
      'android-decrypt-init',
      'android-decrypt-aad',
      'android-decrypt-final',
    };
    expect(NativeSupportDiagnostic.phases, containsAll(androidPhases));
    expect(
      NativeSupportDiagnostic.reasons,
      containsAll(const {
        'keystore',
        'user-not-authenticated',
        'invalid-key',
        'authentication-tag',
        'crypto',
      }),
    );

    for (final phase in androidPhases) {
      final withoutPlatformCode = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': phase,
        'reason': 'crypto',
      });
      expect(withoutPlatformCode.keystoreStatus, isNull);

      final withPlatformCode = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': phase,
        'reason': 'keystore',
        'keystoreStatus': 10,
      });
      expect(withPlatformCode.keystoreStatus, 10);
      expect(withPlatformCode.osStatus, isNull);
      expect(withPlatformCode.nativeStatus, isNull);
    }

    for (final invalid in <Object?>[
      {
        'version': 1,
        'phase': 'android-encrypt-aad',
        'reason': 'keystore',
        'keystoreStatus': -1,
      },
      {
        'version': 1,
        'phase': 'android-decrypt-final',
        'reason': 'keystore',
        'keystoreStatus': 2147483648,
      },
      {
        'version': 1,
        'phase': 'android-encrypt-final',
        'reason': 'keystore',
        'nativeStatus': 0,
      },
      {
        'version': 1,
        'phase': 'signing-round-finish',
        'reason': 'native',
        'nativeStatus': 8,
        'keystoreStatus': 10,
      },
      {
        'version': 1,
        'phase': 'android-decrypt-aad',
        'reason': 'crypto',
        'message': 'secret provider exception',
      },
      {'version': 1, 'phase': 'android-decrypt-aad', 'reason': 'IOS-A00'},
    ]) {
      expect(NativeSupportDiagnostic.tryParse(invalid), isNull);
    }
  });
}
