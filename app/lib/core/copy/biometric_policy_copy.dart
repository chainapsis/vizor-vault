import '../l10n/vault_l10n.dart';
import '../native/biometric_policy_change.dart';

String biometricPolicyChangeText(BiometricPolicyChange change) =>
    l10n.biometricPolicyChanged(biometricLabel(change.name));

/// The name shown for a biometric kind. [wireName] is the English value native
/// sends; it stays untouched wherever the app compares or returns it.
String biometricLabel(String wireName) => switch (wireName) {
  'Face ID' => l10n.faceId,
  'Touch ID' => l10n.touchId,
  'Optic ID' => l10n.opticId,
  'Fingerprint' => l10n.fingerprint,
  'Biometrics' => l10n.biometrics,
  _ => wireName,
};

String credentialStepsLabel({
  required bool usesPassword,
  required String biometricName,
}) => usesPassword
    ? l10n.passwordThenBiometric(biometricLabel(biometricName))
    : l10n.pinThenBiometric(biometricLabel(biometricName));
