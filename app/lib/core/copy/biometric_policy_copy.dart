import '../native/biometric_policy_change.dart';

String biometricPolicyChangeText(BiometricPolicyChange change) =>
    '${change.name} changed on this phone. You can turn it on again in Settings > Unlock method.';
