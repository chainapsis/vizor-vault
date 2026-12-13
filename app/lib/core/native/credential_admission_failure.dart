import 'package:flutter/services.dart';

import 'biometric_policy_change.dart';
import 'generated/vault_native_status.dart';
import 'native_support_diagnostic.dart';
import 'retirement_diagnostic.dart';

/// Only general-purpose pre-admission failures use this allowlist. Secret
/// verify/commit/revoke never decode error envelopes.
const credentialAdmissionCodes = {
  ...biometricPolicyChangeCodes,
  'vault_native_status',
  'vault_busy',
  'vault_inactive',
  'vault_cancelled',
  'vault_denied',
  'vault_expired',
  'vault_unavailable',
  'vault_storage',
  'vault_custody_missing',
  'vault_custody_corrupt',
  'vault_network_mismatch',
  'invalid_argument',
  'invalid_vault_inventory',
  'vault_native',
  'vault_already_exists',
  'vault_missing',
  'vault_corrupt',
  'vault_not_empty',
  'vault_wallet_full',
  'vault_phrase_interrupted',
  'vault_screen_capture_active',
  'vault_screenshot_taken',
  'vault_recovery_screenshot_exposure',
  'vault_recovery_interrupted',
  'vault_invalid_input',
  'vault_binding_mismatch',
  'vault_signing_failed',
  'vault_camera_permission',
  'vault_resource_limit',
  'vault_unsupported_request',
  'vault_unsupported_version',
  'vault_round_continuation_unavailable',
  'vault_unsupported_address',
  'vault_external_sapling_recipient',
  'vault_orchard_inflow',
  'vault_sapling_new_funds',
  'vault_one_time_address_verification_disabled',
  'vault_pq_transparent_signing_disabled',
  'vault_consensus_branch_expiry',
  'vault_expiry_out_of_range',
  'unsupported_request',
  'unsupported_version',
  'one_time_address_verification_disabled',
  'pq_transparent_signing_disabled',
};

// Only fixed codes, numeric status carriers and bounded diagnostics are decoded.
// Provider messages and arbitrary nested values never become application objects.
PlatformException credentialAdmissionFailure(ByteData reply) {
  final buffer = ReadBuffer(reply);
  String code = 'credential_admission_unavailable';
  try {
    if (buffer.getUint8() != 1) throw const FormatException();
    code = _allowedString(buffer, credentialAdmissionCodes);
    final messageType = buffer.getUint8();
    if (messageType == 7) {
      buffer.getUint8List(const StandardMessageCodec().readSize(buffer));
    } else if (messageType != 0) {
      throw const FormatException();
    }
    final details = code == 'vault_native_status'
        ? _nativeStatusDetails(buffer)
        : _diagnostic(buffer);
    if (code == 'vault_native_status') {
      final status = VaultNativeStatus.fromWire(details?['nativeStatus']);
      // Keep this admission boundary's existing set of request causes. A raw
      // carrier does not broaden what the credential entry point publishes.
      if (!credentialAdmissionCodes.contains('vault_${status.refusalName}') &&
          !credentialAdmissionCodes.contains(status.refusalName)) {
        return PlatformException(code: 'credential_admission_unavailable');
      }
    }
    return PlatformException(code: code, details: details);
  } catch (_) {
    // Preserve a recognized fixed code even if its optional detail is malformed.
    return PlatformException(code: code);
  }
}

Map<String, Object> _nativeStatusDetails(ReadBuffer buffer) {
  if (buffer.getUint8() != 13) throw const FormatException();
  final count = const StandardMessageCodec().readSize(buffer);
  if (count < 1 || count > 2) throw const FormatException();
  final result = <String, Object>{};
  for (var i = 0; i < count; i++) {
    final key = _allowedString(buffer, const {'nativeStatus', 'diagnostic'});
    if (result.containsKey(key)) throw const FormatException();
    if (key == 'nativeStatus') {
      final type = buffer.getUint8();
      final value = switch (type) {
        3 => buffer.getInt32(),
        4 => buffer.getInt64(),
        _ => throw const FormatException(),
      };
      if (VaultNativeStatus.fromWire(value) == VaultNativeStatus.ok) {
        throw const FormatException();
      }
      result[key] = value;
    } else {
      final diagnostic = _diagnostic(buffer, requireEnd: false);
      if (diagnostic == null ||
          NativeSupportDiagnostic.tryParse(diagnostic) == null) {
        throw const FormatException();
      }
      result[key] = diagnostic;
    }
  }
  if (!result.containsKey('nativeStatus') || buffer.hasRemaining) {
    throw const FormatException();
  }
  return result;
}

String _allowedString(ReadBuffer buffer, Set<String> allowed) {
  if (buffer.getUint8() != 7) throw const FormatException();
  final length = const StandardMessageCodec().readSize(buffer);
  if (length > 64) throw const FormatException();
  final bytes = buffer.getUint8List(length);
  for (final value in allowed) {
    if (value.length != bytes.length) continue;
    var matches = true;
    for (var i = 0; i < bytes.length; i++) {
      if (value.codeUnitAt(i) != bytes[i]) {
        matches = false;
        break;
      }
    }
    if (matches) return value;
  }
  throw const FormatException();
}

Map<String, Object>? _diagnostic(ReadBuffer buffer, {bool requireEnd = true}) {
  if (buffer.getUint8() != 13) return null;
  final count = const StandardMessageCodec().readSize(buffer);
  if (count < 2 || count > 4) return null;
  final result = <String, Object>{};
  for (var i = 0; i < count; i++) {
    final key = _allowedString(buffer, const {
      'version',
      'phase',
      'reason',
      'osStatus',
      'nativeStatus',
      'keystoreStatus',
    });
    if (result.containsKey(key)) return null;
    if (key == 'phase') {
      result[key] = _allowedString(buffer, {
        ...NativeSupportDiagnostic.phases,
        ...RetirementDiagnostic.phases,
      });
    } else if (key == 'reason') {
      result[key] = _allowedString(buffer, NativeSupportDiagnostic.reasons);
    } else {
      final type = buffer.getUint8();
      result[key] = switch (type) {
        3 => buffer.getInt32(),
        4 => buffer.getInt64(),
        _ => throw const FormatException(),
      };
    }
  }
  if (requireEnd && buffer.hasRemaining) return null;
  return result;
}
