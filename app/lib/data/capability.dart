import 'recovery_service.dart';

enum CapabilityPlatform { android, ios, unknown }

enum CapabilityStatus { available, unsupported, unverified, malformed }

class CapabilityProfile {
  const CapabilityProfile({
    required this.id,
    required this.status,
    required this.reason,
    this.securityLevel,
    this.hardwareAuthentication,
  });

  final String id;
  final CapabilityStatus status;
  final String reason;
  final String? securityLevel;
  final bool? hardwareAuthentication;

  String get name => switch (id) {
    'android-strongbox' => 'Android StrongBox',
    'android-tee' => 'Android trusted environment',
    'ios-keychain-device-passcode' => 'iOS device-only Keychain',
    _ => 'Unknown protection profile',
  };

  String get statusLabel => switch (status) {
    CapabilityStatus.available => 'Primitive observed',
    CapabilityStatus.unsupported => 'Unavailable',
    CapabilityStatus.unverified => 'Unverified',
    CapabilityStatus.malformed => 'Invalid observation',
  };
}

class CapabilityAssessment {
  const CapabilityAssessment._({
    required this.platform,
    required this.status,
    required this.physicalValidation,
    required this.details,
    required this.profiles,
    required this.reportValid,
  });

  factory CapabilityAssessment.fromNative(Map<String, dynamic> source) {
    final platform = _platform(source['platform']);
    final status = _status(source['status']);
    final physicalValidation = source['physicalValidation'];
    final details = _stringList(source['details']);
    final rawProfiles = source['profiles'];

    if (platform == CapabilityPlatform.unknown ||
        status == null ||
        physicalValidation != false ||
        details == null ||
        rawProfiles is! List ||
        rawProfiles.isEmpty) {
      return CapabilityAssessment.malformed();
    }

    final profiles = <CapabilityProfile>[];
    for (final item in rawProfiles) {
      final profile = _profile(platform, item);
      if (profile == null || profiles.any((known) => known.id == profile.id)) {
        return CapabilityAssessment.malformed();
      }
      profiles.add(profile);
    }
    final derivedStatus =
        profiles.any((profile) => profile.status == CapabilityStatus.available)
        ? CapabilityStatus.available
        : profiles.any(
            (profile) => profile.status == CapabilityStatus.unverified,
          )
        ? CapabilityStatus.unverified
        : CapabilityStatus.unsupported;
    if (derivedStatus != status) return CapabilityAssessment.malformed();

    return CapabilityAssessment._(
      platform: platform,
      status: status,
      physicalValidation: physicalValidation,
      details: List.unmodifiable(details),
      profiles: List.unmodifiable(profiles),
      reportValid: true,
    );
  }

  factory CapabilityAssessment.malformed() => const CapabilityAssessment._(
    platform: CapabilityPlatform.unknown,
    status: CapabilityStatus.malformed,
    physicalValidation: false,
    details: <String>[
      'The native capability observation was missing or invalid.',
    ],
    profiles: <CapabilityProfile>[],
    reportValid: false,
  );

  factory CapabilityAssessment.unavailable() => const CapabilityAssessment._(
    platform: CapabilityPlatform.unknown,
    status: CapabilityStatus.unverified,
    physicalValidation: false,
    details: <String>['Native capability inspection is unavailable.'],
    profiles: <CapabilityProfile>[],
    reportValid: false,
  );

  final CapabilityPlatform platform;
  final CapabilityStatus status;
  final bool physicalValidation;
  final List<String> details;
  final List<CapabilityProfile> profiles;
  final bool reportValid;

  bool get primitivesObserved =>
      reportValid &&
      status == CapabilityStatus.available &&
      profiles.any((profile) => profile.status == CapabilityStatus.available);

  /// A runtime observation permits an attempt, never physical acceptance or
  /// key access. Native storage enforces the exact selected profile again.
  List<RecoveryProfile> get recoveryProfiles => reportValid
      ? List.unmodifiable(
          RecoveryProfile.values.where(
            (candidate) => profiles.any(
              (profile) =>
                  profile.id == candidate.wireId &&
                  profile.status == CapabilityStatus.available,
            ),
          ),
        )
      : const [];

  /// Prefer measured StrongBox, then measured TEE. The native store verifies
  /// the chosen profile again on the actual persistent key.
  RecoveryProfile? get preferredRecoveryProfile {
    final available = recoveryProfiles;
    for (final profile in const [
      RecoveryProfile.androidStrongBox,
      RecoveryProfile.androidTee,
      RecoveryProfile.iosKeychain,
    ]) {
      if (available.contains(profile)) return profile;
    }
    return null;
  }

  String get platformLabel => switch (platform) {
    CapabilityPlatform.android => 'Android',
    CapabilityPlatform.ios => 'iOS',
    CapabilityPlatform.unknown => 'Unknown platform',
  };

  String get observationTitle => switch (status) {
    CapabilityStatus.available => 'Protected storage available',
    CapabilityStatus.unsupported => 'Required protection unavailable',
    CapabilityStatus.unverified => 'Protection could not be verified',
    CapabilityStatus.malformed => 'Protection result could not be verified',
  };

  String get custodyMessage => primitivesObserved
      ? 'Use your screen lock to open this wallet. Signing, account sharing and recovery words each ask for it again.'
      : 'This phone could not confirm the protection needed to create or restore a wallet.';

  static CapabilityPlatform _platform(Object? value) => switch (value) {
    'android' => CapabilityPlatform.android,
    'ios' => CapabilityPlatform.ios,
    _ => CapabilityPlatform.unknown,
  };

  static CapabilityStatus? _status(Object? value) => switch (value) {
    'available' => CapabilityStatus.available,
    'unsupported' => CapabilityStatus.unsupported,
    'unverified' => CapabilityStatus.unverified,
    _ => null,
  };

  static List<String>? _stringList(Object? value) {
    if (value is! List || value.any((item) => item is! String)) return null;
    return value.cast<String>();
  }

  static CapabilityProfile? _profile(
    CapabilityPlatform platform,
    Object? value,
  ) {
    if (value is! Map) return null;
    final id = value['id'];
    final status = _status(value['status']);
    final reason = value['reason'];
    if (id is! String ||
        status == null ||
        reason is! String ||
        reason.isEmpty) {
      return null;
    }

    final allowed = switch (platform) {
      CapabilityPlatform.android => const {
        'android-strongbox',
        'android-tee',
      }.contains(id),
      CapabilityPlatform.ios => id == 'ios-keychain-device-passcode',
      CapabilityPlatform.unknown => false,
    };
    if (!allowed) return null;

    if (platform == CapabilityPlatform.android) {
      final securityLevel = value['securityLevel'];
      final hardwareAuthentication = value['hardwareAuthentication'];
      const levels = {
        'strongbox',
        'trusted_environment',
        'software',
        'unknown_secure',
        'unknown',
        'unverified',
      };
      if (securityLevel is! String ||
          !levels.contains(securityLevel) ||
          hardwareAuthentication is! bool) {
        return null;
      }
      if (status == CapabilityStatus.available) {
        final expectedLevel = id == 'android-strongbox'
            ? 'strongbox'
            : 'trusted_environment';
        if (securityLevel != expectedLevel || !hardwareAuthentication) {
          return null;
        }
      }
      return CapabilityProfile(
        id: id,
        status: status,
        securityLevel: securityLevel,
        hardwareAuthentication: hardwareAuthentication,
        reason: reason,
      );
    }

    return CapabilityProfile(id: id, status: status, reason: reason);
  }
}
