import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/capability.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

Map<String, dynamic> androidObservation({
  String status = 'available',
  bool physicalValidation = false,
  String securityLevel = 'strongbox',
}) => {
  'platform': 'android',
  'status': status,
  'physicalValidation': physicalValidation,
  'details': ['Disposable key inspected.'],
  'profiles': [
    {
      'id': 'android-strongbox',
      'status': status,
      'securityLevel': securityLevel,
      'reason': 'The disposable key matched the requested prototype profile.',
    },
  ],
};

void main() {
  test('hardware-backed protection needs no OS-auth capability', () {
    final observation = androidObservation();
    final assessment = CapabilityAssessment.fromNative(observation);
    expect(assessment.status, CapabilityStatus.available);
    expect(
      assessment.preferredRecoveryProfile,
      RecoveryProfile.androidStrongBox,
    );
  });

  test(
    'runtime profile observation does not establish physical acceptance',
    () {
      final assessment = CapabilityAssessment.fromNative(androidObservation());

      expect(assessment.primitivesObserved, isTrue);
      expect(assessment.physicalValidation, isFalse);
      expect(assessment.recoveryProfiles, [RecoveryProfile.androidStrongBox]);
      expect(
        assessment.preferredRecoveryProfile,
        RecoveryProfile.androidStrongBox,
      );
    },
  );

  test('malformed, unknown, and software observations fail closed', () {
    final cases = <Map<String, dynamic>>[
      {'physicalValidation': false},
      {...androidObservation(), 'platform': 'future-platform'},
      androidObservation(securityLevel: 'software'),
      androidObservation(physicalValidation: true),
      {
        ...androidObservation(),
        'profiles': [
          {
            'id': 'forged-profile',
            'status': 'available',
            'securityLevel': 'strongbox',
            'reason': 'forged',
          },
        ],
      },
    ];

    for (final source in cases) {
      final assessment = CapabilityAssessment.fromNative(source);
      expect(assessment.recoveryProfiles, isEmpty);
      expect(assessment.preferredRecoveryProfile, isNull);
    }
    expect(
      CapabilityAssessment.fromNative(cases.first).status,
      CapabilityStatus.malformed,
    );
  });

  test('iOS observation keeps its platform-specific profile', () {
    final assessment = CapabilityAssessment.fromNative({
      'platform': 'ios',
      'status': 'available',
      'physicalValidation': false,
      'details': [
        'A disposable device-only, device-passcode item was created and removed.',
      ],
      'profiles': [
        {
          'id': 'ios-keychain-device-passcode',
          'status': 'available',
          'reason': 'Required primitives are available at runtime.',
        },
      ],
    });

    expect(assessment.reportValid, isTrue);
    expect(assessment.platform, CapabilityPlatform.ios);
    expect(assessment.profiles.single.securityLevel, isNull);
    expect(assessment.profiles.single.name, 'iOS device-only Keychain');
    expect(assessment.physicalValidation, isFalse);
    expect(assessment.recoveryProfiles, [RecoveryProfile.iosKeychain]);
    expect(assessment.preferredRecoveryProfile, RecoveryProfile.iosKeychain);
  });

  test('StrongBox is preferred regardless of native profile order', () {
    final source = androidObservation();
    (source['profiles'] as List).insert(0, {
      'id': 'android-tee',
      'status': 'available',
      'securityLevel': 'trusted_environment',
      'reason': 'TEE measured independently.',
    });

    expect(
      CapabilityAssessment.fromNative(source).preferredRecoveryProfile,
      RecoveryProfile.androidStrongBox,
    );
  });

  for (final strongBoxStatus in ['unsupported', 'unverified']) {
    test('measured TEE is selected when StrongBox is $strongBoxStatus', () {
      final source = androidObservation(status: strongBoxStatus);
      source['status'] = 'available';
      (source['profiles'] as List).add({
        'id': 'android-tee',
        'status': 'available',
        'securityLevel': 'trusted_environment',
        'reason': 'TEE measured independently.',
      });

      expect(
        CapabilityAssessment.fromNative(source).preferredRecoveryProfile,
        RecoveryProfile.androidTee,
      );
    });
  }

  for (final level in ['software', 'unknown', 'unknown_secure', 'unverified']) {
    test('an available TEE claim at $level never permits setup', () {
      final source = androidObservation();
      source['profiles'] = [
        {
          'id': 'android-tee',
          'status': 'available',
          'securityLevel': level,
          'reason': 'Mismatched actual level.',
        },
      ];

      expect(
        CapabilityAssessment.fromNative(source).preferredRecoveryProfile,
        isNull,
      );
    });
  }
}
