import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/capability.dart';
import 'package:seal/data/recovery_service.dart';

Map<String, dynamic> androidObservation({
  String status = 'available',
  bool physicalValidation = false,
  String securityLevel = 'strongbox',
  bool hardwareAuthentication = true,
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
      'hardwareAuthentication': hardwareAuthentication,
      'reason': 'The disposable key matched the requested prototype profile.',
    },
  ],
};

void main() {
  test(
    'runtime profile observation does not establish physical acceptance',
    () {
      final assessment = CapabilityAssessment.fromNative(androidObservation());

      expect(assessment.primitivesObserved, isTrue);
      expect(assessment.physicalValidation, isFalse);
      expect(assessment.recoveryProfiles, [RecoveryProfile.androidStrongBox]);
    },
  );

  test('malformed, unknown, and software observations fail closed', () {
    final cases = <Map<String, dynamic>>[
      {'physicalValidation': false},
      {...androidObservation(), 'platform': 'future-platform'},
      androidObservation(
        securityLevel: 'software',
        hardwareAuthentication: false,
      ),
      androidObservation(physicalValidation: true),
      {
        ...androidObservation(),
        'profiles': [
          {
            'id': 'forged-profile',
            'status': 'available',
            'securityLevel': 'strongbox',
            'hardwareAuthentication': true,
            'reason': 'forged',
          },
        ],
      },
    ];

    for (final source in cases) {
      final assessment = CapabilityAssessment.fromNative(source);
      expect(assessment.recoveryProfiles, isEmpty);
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
  });
}
