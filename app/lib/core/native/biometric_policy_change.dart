enum BiometricPolicyChange {
  faceId('face_id', 'Face ID'),
  touchId('touch_id', 'Touch ID'),
  opticId('optic_id', 'Optic ID'),
  fingerprint('fingerprint', 'Fingerprint'),
  biometrics('biometrics', 'Biometrics');

  const BiometricPolicyChange(this.codeSuffix, this.name);

  final String codeSuffix;
  final String name;

  static BiometricPolicyChange? fromCode(String code) => switch (code) {
    'vault_biometric_policy_changed_face_id' ||
    'biometric_policy_changed_face_id' => faceId,
    'vault_biometric_policy_changed_touch_id' ||
    'biometric_policy_changed_touch_id' => touchId,
    'vault_biometric_policy_changed_optic_id' ||
    'biometric_policy_changed_optic_id' => opticId,
    'vault_biometric_policy_changed_fingerprint' ||
    'biometric_policy_changed_fingerprint' => fingerprint,
    'vault_biometric_policy_changed_biometrics' ||
    'biometric_policy_changed_biometrics' => biometrics,
    _ => null,
  };
}

const biometricPolicyChangeCodes = {
  'vault_biometric_policy_changed_face_id',
  'vault_biometric_policy_changed_touch_id',
  'vault_biometric_policy_changed_optic_id',
  'vault_biometric_policy_changed_fingerprint',
  'vault_biometric_policy_changed_biometrics',
  'biometric_policy_changed_face_id',
  'biometric_policy_changed_touch_id',
  'biometric_policy_changed_optic_id',
  'biometric_policy_changed_fingerprint',
  'biometric_policy_changed_biometrics',
};
