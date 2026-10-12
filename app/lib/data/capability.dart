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
    'ios-keychain-user-presence' => 'iOS device-only Keychain',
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
      if (profile == null) return CapabilityAssessment.malformed();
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

  // The current native app has no vault, protected seed access, production
  // authorization, or signing operation. Probe observations cannot turn those
  // missing capabilities into a usable custody profile.
  static const bool nativeVaultImplemented = false;
  static const bool nativeAuthorizationImplemented = false;
  static const bool nativeSigningImplemented = false;

  bool get primitivesObserved =>
      reportValid &&
      status == CapabilityStatus.available &&
      profiles.any((profile) => profile.status == CapabilityStatus.available);

  bool get custodyEligible =>
      nativeVaultImplemented &&
      nativeAuthorizationImplemented &&
      nativeSigningImplemented &&
      reportValid &&
      physicalValidation &&
      _acceptedProfile != null;

  CapabilityProfile? get _acceptedProfile {
    for (final profile in profiles) {
      if (profile.status != CapabilityStatus.available) continue;
      if (platform == CapabilityPlatform.android &&
          profile.id == 'android-strongbox' &&
          profile.securityLevel == 'strongbox' &&
          profile.hardwareAuthentication == true) {
        return profile;
      }
      if (platform == CapabilityPlatform.ios &&
          profile.id == 'ios-keychain-user-presence') {
        return profile;
      }
    }
    return null;
  }

  String get platformLabel => switch (platform) {
    CapabilityPlatform.android => 'Android',
    CapabilityPlatform.ios => 'iOS',
    CapabilityPlatform.unknown => 'Unknown platform',
  };

  String get observationTitle => switch (status) {
    CapabilityStatus.available => 'Hardware protection found',
    CapabilityStatus.unsupported => 'Required protection unavailable',
    CapabilityStatus.unverified => 'Protection could not be verified',
    CapabilityStatus.malformed => 'Protection result could not be verified',
  };

  String get custodyMessage => primitivesObserved
      ? 'The temporary check found hardware-backed storage. This app still has no secure vault, access approval, signing, or physical-device verification.'
      : 'No custody profile is available. Vault creation, restore, account export, and signing remain disabled.';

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
      CapabilityPlatform.ios => id == 'ios-keychain-user-presence',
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
