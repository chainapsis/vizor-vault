import Darwin
import Foundation
import LocalAuthentication
import Security

enum IOSVaultFailure: Error, Equatable {
  case inactive, busy, cancelled, expired, denied, unavailable
  case biometricPolicyChangedFaceID, biometricPolicyChangedTouchID
  case biometricPolicyChangedOpticID, biometricPolicyChangedBiometrics
  case recoveryInterrupted, phraseInterrupted, screenCaptureActive, recoveryScreenshotExposure
  /// A screenshot notification retired a secret surface. Distinct from
  /// recording/mirroring (`screenCaptureActive`) so copy names the cause.
  case screenshotTaken
  case alreadyExists, missing, corrupt, storage, native, invalidInput, passphraseMismatch
  case resourceLimit, unsupportedAddress, externalSaplingRecipient, orchardInflow, saplingNewFunds, consensusBranchExpiry, expiryOutOfRange, oneTimeAddressVerificationDisabled
  /// Status 32: the Quantum-Safe setting is off or changed.
  case pqTransparentSigningDisabled, pqTransparentNotOwned
  case unsupportedRequest, unsupportedVersion, roundContinuationUnavailable
  case bindingMismatch, mixedPurpose, signingFailed
  case backupMismatch, backupExhausted
  case custodyMissing, custodyCorrupt
  /// Request or native-selected transaction network mismatch.
  case networkMismatch
  var isBiometricPolicyChange: Bool {
    switch self {
    case .biometricPolicyChangedFaceID, .biometricPolicyChangedTouchID,
         .biometricPolicyChangedOpticID, .biometricPolicyChangedBiometrics: return true
    default: return false
    }
  }
  var channelCode: String {
    switch self {
    case .custodyMissing: return "vault_custody_missing"
    case .biometricPolicyChangedFaceID: return "vault_biometric_policy_changed_face_id"
    case .biometricPolicyChangedTouchID: return "vault_biometric_policy_changed_touch_id"
    case .biometricPolicyChangedOpticID: return "vault_biometric_policy_changed_optic_id"
    case .biometricPolicyChangedBiometrics: return "vault_biometric_policy_changed_biometrics"
    case .custodyCorrupt: return "vault_custody_corrupt"
    case .alreadyExists: return "vault_already_exists"
    case .resourceLimit: return "vault_resource_limit"
    case .unsupportedRequest: return "vault_unsupported_request"
    case .unsupportedVersion: return "vault_unsupported_version"
    case .roundContinuationUnavailable: return "vault_round_continuation_unavailable"
    case .unsupportedAddress: return "vault_unsupported_address"
    case .externalSaplingRecipient: return "vault_external_sapling_recipient"
    case .orchardInflow: return "vault_orchard_inflow"
    case .saplingNewFunds: return "vault_sapling_new_funds"
    case .consensusBranchExpiry: return "vault_consensus_branch_expiry"
    case .expiryOutOfRange: return "vault_expiry_out_of_range"
    case .oneTimeAddressVerificationDisabled: return "one_time_address_verification_disabled"
    case .pqTransparentSigningDisabled: return "pq_transparent_signing_disabled"
    case .pqTransparentNotOwned: return "vault_pq_transparent_not_owned"
    case .networkMismatch: return "vault_network_mismatch"
    case .recoveryInterrupted: return "vault_recovery_interrupted"
    case .phraseInterrupted: return "vault_phrase_interrupted"
    case .screenCaptureActive: return "vault_screen_capture_active"
    case .recoveryScreenshotExposure: return "vault_recovery_screenshot_exposure"
    case .screenshotTaken: return "vault_screenshot_taken"
    case .invalidInput: return "vault_invalid_input"
    case .bindingMismatch: return "vault_binding_mismatch"
    case .mixedPurpose: return "vault_mixed_purpose"
    case .signingFailed: return "vault_signing_failed"
    case .backupMismatch: return "vault_backup_mismatch"
    case .backupExhausted: return "vault_backup_exhausted"
    case .passphraseMismatch: return "vault_passphrase_mismatch"
    default: return "vault_\(self)"
    }
  }

  /// Typed request refusals only; custody and cleanup status policies stay at their call sites.
  static func requestRefusal(_ status: UInt32) -> Self? {
    switch status {
    case 1: return .invalidInput
    case 3: return .bindingMismatch
    case 8: return .signingFailed
    case 11: return .networkMismatch
    case 13: return .resourceLimit
    case 19: return .unsupportedAddress
    case 27: return .externalSaplingRecipient
    case 28: return .orchardInflow
    case 29: return .saplingNewFunds
    case 30: return .mixedPurpose
    case 20: return .consensusBranchExpiry
    case 31: return .expiryOutOfRange
    case 21: return .oneTimeAddressVerificationDisabled
    case 32: return .pqTransparentSigningDisabled
    case 33: return .pqTransparentNotOwned
    case 22: return .unsupportedRequest
    case 23: return .unsupportedVersion
    case 26: return .roundContinuationUnavailable
    default: return nil
    }
  }

  /// Internal session faults are process-custody failures, never a retryable request refusal.
  static func ownerFailure(_ status: UInt32) -> Self? {
    status == 9 ? .storage : requestRefusal(status)
  }

  // Apply only to errors from fixed protected storage or its decoded payload.
  var custodyReadFailure: Self {
    switch self {
    case .missing: return .custodyMissing
    case .corrupt: return .custodyCorrupt
    default: return self
    }
  }

  static func keychain(_ status: OSStatus) -> Self {
    switch status {
    case errSecDuplicateItem: return .alreadyExists
    case errSecItemNotFound: return .missing
    case errSecUserCanceled: return .cancelled
    case errSecAuthFailed: return .denied
    case errSecInteractionNotAllowed, errSecNotAvailable: return .unavailable
    case errSecDecode: return .corrupt
    default: return .storage
    }
  }
}

protocol IOSVaultKeychain {
  func add(_ query: CFDictionary) -> OSStatus
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?)
  func delete(_ query: CFDictionary) -> OSStatus
}

struct IOSSystemVaultKeychain: IOSVaultKeychain {
  func add(_ query: CFDictionary) -> OSStatus { SecItemAdd(query, nil) }
  func delete(_ query: CFDictionary) -> OSStatus { SecItemDelete(query) }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query, &value)
    return (status, value)
  }
}

/// The native-selected protocol network (`vault_signer_network` wire values).
/// Only explicit Settings activation changes it; QR data never selects it.
enum IOSVaultNetwork: UInt32 {
  case mainnet = 1, testnet = 2

  var label: String { self == .mainnet ? "mainnet" : "testnet" }

  static var selected: IOSVaultNetwork {
    guard let network = IOSVaultNetwork(rawValue: vault_signer_network()) else {
      preconditionFailure("The native library selects exactly one supported network.")
    }
    return network
  }
}

#if DEBUG
/// Fixed identity used by the isolated single-record fixture.
struct IOSVaultIdentity: Hashable {
  let service: String
  let account: String
  let marker: Data

  static let bound = IOSVaultIdentity(
    service: "com.keplr.vizor.vault.vault.v3", account: "bip39-english-24-mainnet-0",
    marker: Data("vault-v3/bip39-english-24/mainnet/0/80/device-passcode".utf8))

  /// The sole fixed custody identity, independent of transaction network.
  static let known: [IOSVaultIdentity] = [bound]
}

#endif

enum IOSVaultQueries {
  static let payloadBytes = 80

  #if DEBUG
  /// The bound policy marker for this namespace’s network.
  static var policyMarker: Data { IOSVaultIdentity.bound.marker }

  /// The bound identity for this namespace’s network.
  static func identity() -> [String: Any] { identity(.bound) }

  static func identity(_ value: IOSVaultIdentity) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: value.service,
      kSecAttrAccount as String: value.account,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  /// Current custody is usable only through the device passcode.
  static func addition(_ value: CFData, context: LAContext,
                       identity target: IOSVaultIdentity = .bound) -> CFDictionary? {
    guard let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .devicePasscode, nil
    ) else { return nil }
    var query = identity(target)
    query[kSecAttrAccessControl as String] = access
    query[kSecAttrGeneric as String] = target.marker
    query[kSecValueData as String] = value
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func retrieval(context: LAContext, identity target: IOSVaultIdentity = .bound) -> CFDictionary {
    var query = identity(target)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnData as String] = true
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func inventory(context: LAContext, identity target: IOSVaultIdentity = .bound) -> CFDictionary {
    var query = identity(target)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func removal(context: LAContext, identity target: IOSVaultIdentity = .bound) -> CFDictionary {
    var query = identity(target)
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  /// Noninteractive existence only. An item that needs authentication for
  /// attributes still exists; unknown provider results are never absence.
  static func exists(_ keychain: IOSVaultKeychain, _ target: IOSVaultIdentity) throws -> Bool {
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    switch keychain.copy(inventory(context: context, identity: target)).0 {
    case errSecItemNotFound: return false
    case errSecSuccess, errSecInteractionNotAllowed: return true
    default: throw IOSVaultFailure.unavailable
    }
  }

  /// Public presence only. Authentication-required attributes still prove the
  /// fixed identity exists; an unknown provider result is never absence.
  static func presentIdentities(_ keychain: IOSVaultKeychain, network: IOSVaultNetwork = .mainnet,
                                diagnostics: IOSRetirementDiagnosticTrace? = nil) throws -> Set<IOSVaultIdentity> {
    var present: Set<IOSVaultIdentity> = []
    for identity in IOSVaultIdentity.known {
      let context = LAContext()
      context.interactionNotAllowed = true
      context.touchIDAuthenticationAllowableReuseDuration = 0
      defer { context.invalidate() }
      let status = keychain.copy(inventory(context: context, identity: identity)).0
      switch status {
      case errSecItemNotFound: continue
      case errSecSuccess, errSecInteractionNotAllowed: present.insert(identity)
      default: diagnostics?.fail(.keychainPresence, osStatus: status); throw IOSVaultFailure.unavailable
      }
    }
    return present
  }
  #endif
}

#if DEBUG
/// Fixed-file removal for the isolated single-record fixture.
enum IOSVaultRemoval {
  static func perform(keychain: IOSVaultKeychain, expectations: IOSVaultExpectations,
                      network: IOSVaultNetwork = .mainnet) -> Result<Void, IOSVaultFailure> {
    let prepared: IOSPreparedVaultExpectationRemoval
    do { prepared = try IOSVaultStorage.withLock { try expectations.prepareRemoval() } }
    catch IOSVaultFailure.missing { return .failure(.missing) }
    catch { return .failure(.storage) }
    return perform(keychain: keychain, prepared: prepared, network: network)
  }

  static func perform(keychain: IOSVaultKeychain, prepared: IOSPreparedVaultExpectationRemoval,
                      network: IOSVaultNetwork = .mainnet) -> Result<Void, IOSVaultFailure> {
    IOSVaultStorage.withLock {
      do {
        try mutateLocked(keychain: keychain, prepared: prepared, network: network)
        try prepared.close()
        return .success(())
      } catch {
        try? prepared.close()
        return .failure(.storage)
      }
    }
  }

  /// The retirement flow owns the first and only descriptor-close result.
  static func mutateHeld(keychain: IOSVaultKeychain, prepared: IOSPreparedVaultExpectationRemoval,
                         network: IOSVaultNetwork = .mainnet, diagnostics: IOSRetirementDiagnosticTrace? = nil) throws {
    try IOSVaultStorage.withLock { try mutateLocked(keychain: keychain, prepared: prepared, network: network, diagnostics: diagnostics) }
  }

  private static func mutateLocked(keychain: IOSVaultKeychain, prepared: IOSPreparedVaultExpectationRemoval,
                                   network: IOSVaultNetwork, diagnostics: IOSRetirementDiagnosticTrace? = nil) throws {
    do { try prepared.requireCurrent() }
    catch { diagnostics?.fail(.witnessCheck); throw error }
    let identities: Set<IOSVaultIdentity>
    do { identities = try IOSVaultQueries.presentIdentities(keychain, network: network, diagnostics: diagnostics) }
    catch { throw IOSVaultFailure.storage }
    for identity in IOSVaultIdentity.known where identities.contains(identity) {
      do { try prepared.requireCurrent() }
      catch { diagnostics?.fail(.witnessCheck); throw error }
      let context = LAContext()
      context.interactionNotAllowed = true
      context.touchIDAuthenticationAllowableReuseDuration = 0
      defer { context.invalidate() }
      let status = keychain.delete(IOSVaultQueries.removal(context: context, identity: identity))
      guard status == errSecSuccess || status == errSecItemNotFound else {
        diagnostics?.fail(.keychainDelete, osStatus: status); throw IOSVaultFailure.storage
      }
      try requireAbsent(keychain, identity, diagnostics: diagnostics)
    }
    // A fixed identity that appeared or could not be proven absent must not be
    // orphaned by removing the marker.
    for identity in IOSVaultIdentity.known { try requireAbsent(keychain, identity, diagnostics: diagnostics) }
    // The installation expectation is the last persistent item removed.
    do { try prepared.removeVerified() }
    catch { diagnostics?.fail(.witnessRemoval); throw error }
    do { try prepared.requireAbsent() }
    catch { diagnostics?.fail(.witnessAbsence); throw error }
    for identity in IOSVaultIdentity.known { try requireAbsent(keychain, identity, diagnostics: diagnostics) }
  }

  private static func requireAbsent(_ keychain: IOSVaultKeychain, _ identity: IOSVaultIdentity,
                                    diagnostics: IOSRetirementDiagnosticTrace? = nil) throws {
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    let (status, result) = keychain.copy(IOSVaultQueries.inventory(context: context, identity: identity))
    guard status == errSecItemNotFound, result == nil else {
      diagnostics?.fail(.keychainAbsence, osStatus: status); throw IOSVaultFailure.storage
    }
  }
}
#endif

enum IOSVaultInspectionIssue: String {
  case markerCorrupt = "IOS-M01", markerUnavailable = "IOS-M02", markerMissing = "IOS-M03"
  case keychainMissing = "IOS-K01", keychainCorrupt = "IOS-K02"
  case interactionRequired = "IOS-K03", keychainUnavailable = "IOS-K04", keychainFailure = "IOS-K05"
  case attributesInvalid = "IOS-A00", serviceMismatch = "IOS-A01", accountMismatch = "IOS-A02"
  case synchronizationMismatch = "IOS-A03", accessibilityMismatch = "IOS-A04"
  case policyMismatch = "IOS-A05", unexpectedData = "IOS-A06", accessControlMismatch = "IOS-A07"
}

/// A bounded failure location only; never item values, payloads or OS error text.
struct IOSVaultInventoryObservation {
  let state: IOSVaultInventory
  let issue: IOSVaultInspectionIssue?
  let recoveryEligible: Bool

  init(_ state: IOSVaultInventory, _ issue: IOSVaultInspectionIssue? = nil,
       recoveryEligible: Bool = false) {
    self.state = state
    self.issue = issue
    self.recoveryEligible = recoveryEligible
  }

  var wire: [String: Any] {
    var value = state.wire
    if let issue { value["inspectionCode"] = issue.rawValue }
    value["recoveryEligible"] = recoveryEligible
    return value
  }
}

/// LOCKED is a passive candidate: public metadata either matches the creation
/// contract or is authentication-gated for the exact fixed v3 identity. It
/// becomes usable only when the same custody generation owns a native viewing
/// context installed from a fully validated combined protected result.
enum IOSVaultInventory: String {
  case empty, locked, missing, inconsistent, corrupt, unavailable

  var wire: [String: Any] {
    var value: [String: Any] = ["version": 1, "state": rawValue]
    if self == .locked {
      value["profile"] = "ios-keychain-device-passcode"
    }
    return value
  }

#if DEBUG
  static func inspect(keychain: IOSVaultKeychain,
                      expectations: IOSVaultExpectations,
                      network: IOSVaultNetwork = .mainnet) -> Self {
    observe(keychain: keychain, expectations: expectations, network: network).state
  }

  static func observe(keychain: IOSVaultKeychain,
                      expectations: IOSVaultExpectations,
                      network: IOSVaultNetwork = .mainnet,
                      retirementDiagnostics: IOSRetirementDiagnosticTrace? = nil) -> IOSVaultInventoryObservation {
    do {
      if try expectations.readPendingCreation() != nil {
        return IOSVaultInventoryObservation(.unavailable, .markerUnavailable)
      }
    } catch let failure as IOSVaultFailure {
      return failure == .corrupt
        ? IOSVaultInventoryObservation(.corrupt, .markerCorrupt)
        : IOSVaultInventoryObservation(.unavailable, .markerUnavailable)
    } catch { return IOSVaultInventoryObservation(.unavailable, .markerUnavailable) }
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    return IOSVaultStorage.withLock {
      inspectUsing(keychain: keychain, context: context, network: network,
                   readForm: { try expectations.readForm() }, retirementDiagnostics: retirementDiagnostics)
    }
  }

  /// The exact native owner supplies a fresh context and handles cancellation.
  /// Never hold the storage lock while Keychain may present authentication UI.
  static func observeAuthenticated(keychain: IOSVaultKeychain,
                                   expectations: IOSVaultExpectations,
                                   context: LAContext,
                                   network: IOSVaultNetwork = .mainnet) -> Result<IOSVaultInventoryObservation, IOSVaultFailure> {
    do {
      if try IOSVaultStorage.withLock({ try expectations.readPendingCreation() }) != nil {
        return .success(IOSVaultInventoryObservation(.unavailable, .markerUnavailable))
      }
    } catch let failure as IOSVaultFailure {
      return .success(failure == .corrupt
        ? IOSVaultInventoryObservation(.corrupt, .markerCorrupt)
        : IOSVaultInventoryObservation(.unavailable, .markerUnavailable))
    } catch { return .success(IOSVaultInventoryObservation(.unavailable, .markerUnavailable)) }
    var form: IOSVaultExpectationForm?
    var authenticationFailure: IOSVaultFailure?
    let observed = inspectUsing(keychain: keychain, context: context, network: network,
                               readForm: {
                                 form = try IOSVaultStorage.withLock { try expectations.readForm() }
                                 return form
                               }, providerStatus: {
                                 authenticationFailure = authenticatedOperationFailure($0)
                               })
    if let authenticationFailure { return .failure(authenticationFailure) }
    guard observed.state == .locked else {
      return .success(observed)
    }
    do {
      guard try IOSVaultStorage.withLock({ try expectations.readForm() }) == form else {
        return .success(IOSVaultInventoryObservation(.inconsistent, .markerMissing))
      }
    } catch let failure as IOSVaultFailure {
      return .success(failure == .corrupt
        ? IOSVaultInventoryObservation(.corrupt, .markerCorrupt)
        : IOSVaultInventoryObservation(.unavailable, .markerUnavailable))
    } catch { return .success(IOSVaultInventoryObservation(.unavailable, .markerUnavailable)) }
    return .success(observed)
  }

  /// Only an interactive inspection promotes exact authentication outcomes to
  /// operation failures. Passive inventory keeps its public provider diagnosis.
  private static func authenticatedOperationFailure(_ status: OSStatus) -> IOSVaultFailure? {
    switch status {
    case errSecUserCanceled: return .cancelled
    case errSecAuthFailed: return .denied
    default: return nil
    }
  }

  private static func providerFailure(_ status: OSStatus) -> IOSVaultInventoryObservation {
    switch status {
    case errSecDecode: return IOSVaultInventoryObservation(.corrupt, .keychainCorrupt)
    case errSecInteractionNotAllowed: return IOSVaultInventoryObservation(.unavailable, .interactionRequired)
    case errSecNotAvailable: return IOSVaultInventoryObservation(.unavailable, .keychainUnavailable)
    default: return IOSVaultInventoryObservation(.unavailable, .keychainFailure)
    }
  }

  /// Every fixed app-owned identity is observed before the marker is
  /// interpreted. Empty therefore means marker absence plus total absence.
  private static func inspectUsing(keychain: IOSVaultKeychain, context: LAContext, network: IOSVaultNetwork,
                                   readForm: () throws -> IOSVaultExpectationForm?,
                                   providerStatus: (OSStatus) -> Void = { _ in },
                                   retirementDiagnostics: IOSRetirementDiagnosticTrace? = nil) -> IOSVaultInventoryObservation {
    let form: IOSVaultExpectationForm?
    do { form = try readForm() }
    catch let failure as IOSVaultFailure {
      return failure == .corrupt
        ? IOSVaultInventoryObservation(.corrupt, .markerCorrupt)
        : IOSVaultInventoryObservation(.unavailable, .markerUnavailable)
    }
    catch { return IOSVaultInventoryObservation(.unavailable, .markerUnavailable) }
    var present: Set<IOSVaultIdentity> = []
    for identity in IOSVaultIdentity.known {
      let status = keychain.copy(IOSVaultQueries.inventory(context: context, identity: identity)).0
      // Only final retirement supplies this observer: it requires total absence.
      if status != errSecItemNotFound { retirementDiagnostics?.fail(.finalInventory, osStatus: status) }
      switch status {
      case errSecItemNotFound: continue
      case errSecSuccess, errSecInteractionNotAllowed: present.insert(identity)
      default: providerStatus(status); return providerFailure(status)
      }
    }
    switch form {
    case nil:
      return present.isEmpty
        ? IOSVaultInventoryObservation(.empty)
        : IOSVaultInventoryObservation(.inconsistent, .markerMissing)
    case .bound(let bound)?:
      guard bound == .mainnet else { return IOSVaultInventoryObservation(.corrupt, .markerCorrupt) }
      let expected = IOSVaultIdentity.bound
      guard present == [expected] else {
        return present.isEmpty
          ? IOSVaultInventoryObservation(.missing, .keychainMissing)
          : IOSVaultInventoryObservation(.inconsistent, .markerMissing)
      }
      let observed = inspectItem(keychain: keychain, context: context, identity: expected,
                                 providerStatus: providerStatus)
      if observed.state == .unavailable, observed.issue == .interactionRequired {
        return IOSVaultInventoryObservation(.locked, recoveryEligible: true)
      }
      guard observed.state == .locked else { return observed }
      return IOSVaultInventoryObservation(.locked, recoveryEligible: true)
    }
  }

  private static func inspectItem(keychain: IOSVaultKeychain, context: LAContext,
                                  identity: IOSVaultIdentity,
                                  providerStatus: (OSStatus) -> Void) -> IOSVaultInventoryObservation {
    let (status, result) = keychain.copy(IOSVaultQueries.inventory(context: context, identity: identity))
    switch status {
    case errSecItemNotFound: return IOSVaultInventoryObservation(.missing, .keychainMissing)
    case errSecSuccess: break
    default: providerStatus(status); return providerFailure(status)
    }
    guard let result, CFGetTypeID(result) == CFDictionaryGetTypeID() else {
      return IOSVaultInventoryObservation(.inconsistent, .attributesInvalid)
    }
    let attributes = unsafeBitCast(result, to: CFDictionary.self)
    guard let issue = validateAttributes(attributes, identity: identity, requireData: false).failure
    else { return IOSVaultInventoryObservation(.locked) }
    return IOSVaultInventoryObservation(.inconsistent, issue)
  }

  /// Validates only the fixed public storage contract. A SecAccessControl
  /// value is opaque; its type does not independently reveal the flags used to
  /// create it. New v3 records are created with `.devicePasscode` above.
  static func validateAttributes(
    _ attributes: CFDictionary,
    identity: IOSVaultIdentity,
    requireData: Bool
  ) -> (failure: IOSVaultInspectionIssue?, data: CFData?) {
    validateAttributes(
      attributes, identity: identity, requireData: requireData,
      expectedAccessibility: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly)
  }

  #if DEBUG && targetEnvironment(simulator)
  static func validateSimulatorMeasurementAttributes(
    _ attributes: CFDictionary,
    identity: IOSVaultIdentity,
    requireData: Bool
  ) -> (failure: IOSVaultInspectionIssue?, data: CFData?) {
    validateAttributes(
      attributes, identity: identity, requireData: requireData,
      expectedAccessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
  }
  #endif

  private static func validateAttributes(
    _ attributes: CFDictionary,
    identity: IOSVaultIdentity,
    requireData: Bool,
    expectedAccessibility: CFString
  ) -> (failure: IOSVaultInspectionIssue?, data: CFData?) {
    func value(_ key: CFString) -> CFTypeRef? {
      guard let raw = CFDictionaryGetValue(
        attributes, Unmanaged.passUnretained(key).toOpaque()
      ) else { return nil }
      return unsafeBitCast(raw, to: CFTypeRef.self)
    }
    func equals(_ actual: CFTypeRef?, _ expected: CFTypeRef, type: CFTypeID) -> Bool {
      guard let actual, CFGetTypeID(actual) == type else { return false }
      return CFEqual(actual, expected)
    }

    guard equals(value(kSecAttrService), identity.service as CFString, type: CFStringGetTypeID())
    else { return (.serviceMismatch, nil) }
    guard equals(value(kSecAttrAccount), identity.account as CFString, type: CFStringGetTypeID())
    else { return (.accountMismatch, nil) }
    // Every app-owned query fixes synchronizable=false. Apple may omit that
    // attribute or return the same false value as CFBoolean/CFNumber metadata.
    if let synchronizable = value(kSecAttrSynchronizable) {
      let type = CFGetTypeID(synchronizable)
      if type == CFBooleanGetTypeID() {
        guard !CFBooleanGetValue(unsafeBitCast(synchronizable, to: CFBoolean.self))
        else { return (.synchronizationMismatch, nil) }
      } else if type == CFNumberGetTypeID() {
        var number = 0.0
        guard CFNumberGetValue(
          unsafeBitCast(synchronizable, to: CFNumber.self), .doubleType, &number),
          number == 0
        else { return (.synchronizationMismatch, nil) }
      } else { return (.synchronizationMismatch, nil) }
    }
    guard equals(
      value(kSecAttrAccessible), expectedAccessibility,
      type: CFStringGetTypeID())
    else { return (.accessibilityMismatch, nil) }
    guard equals(value(kSecAttrGeneric), identity.marker as CFData, type: CFDataGetTypeID())
    else { return (.policyMismatch, nil) }
    guard let access = value(kSecAttrAccessControl),
          CFGetTypeID(access) == SecAccessControlGetTypeID()
    else { return (.accessControlMismatch, nil) }

    let returnedData = value(kSecValueData)
    if !requireData {
      return returnedData == nil ? (nil, nil) : (.unexpectedData, nil)
    }
    guard let returnedData, CFGetTypeID(returnedData) == CFDataGetTypeID()
    else { return (.unexpectedData, nil) }
    return (nil, unsafeBitCast(returnedData, to: CFData.self))
  }
#endif
}

/// Owns exactly one Rust allocation; secret buffers are freed and wiped by Rust.
final class IOSNativeVaultBuffer {
  let status: UInt32
  private let lock = NSLock()
  private var allocation: VaultMobileBuffer

  init(_ result: VaultNativeFinishResult) {
    status = result.status
    allocation = result.response
  }

  init(_ result: VaultNativeDisplayResult) {
    status = result.status
    allocation = result.display
  }

  init(_ result: VaultRoundDisplayResult) {
    status = result.status
    allocation = result.metadata_json
  }

  deinit { close() }

  func close() {
    lock.lock()
    let owned = allocation
    allocation = VaultMobileBuffer(data: nil, len: 0)
    lock.unlock()
    vault_mobile_free(owned)
  }

  var isEmptyAllocation: Bool {
    lock.lock(); defer { lock.unlock() }
    return allocation.data == nil && allocation.len == 0
  }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard status == 0, let pointer = allocation.data, allocation.len > 0 else { return nil }
    return body(UnsafeBufferPointer(start: pointer, count: allocation.len))
  }

  fileprivate func publicResult(maximumBytes: Int = 70 * 1024) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard status == 0 else {
      guard allocation.data == nil, allocation.len == 0 else { return .failure(.native) }
      switch status {
      // These results come from account export and render, which read no protected
      // record, so 3 cannot mean custody that fails to derive its identity.
      case 3: return .failure(.bindingMismatch)
      case 5: return .failure(.expired)
      case 11: return .failure(.networkMismatch)

      default: return .failure(.native)
      }
    }
    guard withBytes({ $0.count <= maximumBytes }) == true else { return .failure(.native) }
    return .success(.display(IOSVaultDisplayBuffer(self)))
  }
}

/// Presentation borrows the exact Rust allocation. Discard, timeout and
/// inactivity make this same handle unreadable; there is no Data-copy getter.
final class IOSVaultDisplayBuffer {
  private let buffer: IOSNativeVaultBuffer
  fileprivate init(_ buffer: IOSNativeVaultBuffer) { self.buffer = buffer }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? { buffer.withBytes(body) }
  fileprivate func close() { buffer.close() }
}

/// A viewing handle has no spending authority. Its protected-read owner keeps
/// exact cleanup responsibility until the native camera/review owner takes it.
fileprivate enum IOSVaultReadResult {
  case created
  case inventory(IOSVaultInventoryObservation)
  case display(IOSVaultDisplayBuffer)
  case address(IOSAddressVerificationResult)
  case phrase(IOSPhraseWords)
  case signingRoundReview(IOSSigningRoundReview, IOSQrLifetime)
  case signingRoundResponse(IOSNativeHandle<VaultRoundResponseHandle>, IOSQrLifetime)
  case viewingPrepared(IOSViewingInstallOwner, IOSVaultInventoryObservation)
  case creationViewingPrepared(IOSViewingInstallOwner)
  case passphrasePrepared(IOSPassphraseContextOwner)
  case passphraseOpened

  func closePresentation() {
    if case .display(let buffer) = self { buffer.close() }
    if case .address(let result) = self { result.close() }
    if case .phrase(let words) = self { words.close() }
    if case .signingRoundReview(let review, _) = self { review.close() }
    if case .signingRoundResponse(let response, _) = self { response.close() }
    if case .viewingPrepared(let owner, _) = self { owner.cancel() }
    if case .creationViewingPrepared(let owner) = self { owner.cancel() }
    if case .passphrasePrepared(let owner) = self { _ = owner.cancel() }
  }
}

enum IOSMonotonicClock {
  static func now() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }
  /// Sleep-inclusive on Darwin, unlike CLOCK_UPTIME_RAW.
  static func milliseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000 }
}

enum IOSNativeOwner {
  static func reset() -> Bool {
    let input = Array(#"{"op":"reset"}"#.utf8)
    let output = input.withUnsafeBufferPointer { vault_mobile_call($0.baseAddress, $0.count) }
    defer { vault_mobile_free(output) }
    guard let pointer = output.data, output.len > 0, output.len <= 128,
          let object = try? JSONSerialization.jsonObject(with: Data(bytes: pointer, count: output.len)),
          let dictionary = object as? [String: Any], dictionary.count == 1 else { return false }
    return dictionary["ok"] as? Bool == true
  }
}

enum IOSAccountExportKind: UInt32 {
  case account = 1
  case receiveAddress = 2
}

/// Owns one selected-context export lease from consent until the rendered QR
/// is retired. Cancellation during a native finish suppresses publication;
/// the serial worker performs the final close after that finish returns.
private final class IOSAccountExportOwner {
  private enum Phase: Equatable { case owned, finishing, consumed, closing, closed }
  private let lock = NSLock()
  private let cancelNative: (VaultNativeToken) -> UInt32
  let id: String
  let kind: IOSAccountExportKind
  let deadline: TimeInterval
  private var token: VaultNativeToken
  private var phase = Phase.owned
  private var cancelRequested = false
  private var releaseVerified = true

  init(id: String, kind: IOSAccountExportKind, deadline: TimeInterval,
       token: inout VaultNativeToken, cancel: @escaping (VaultNativeToken) -> UInt32) {
    self.id = id
    self.kind = kind
    self.deadline = deadline
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  /// Returns the native result and whether the exact owner still permits it
  /// to be rendered. The borrowed token is erased before returning.
  func finish<T>(_ body: (VaultNativeToken) -> T) -> (result: T, publish: Bool)? {
    lock.lock()
    guard phase == .owned, !cancelRequested else { lock.unlock(); return nil }
    phase = .finishing
    var borrowed = token
    lock.unlock()
    let result = body(borrowed)
    withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.lock()
    let publish = phase == .finishing && !cancelRequested
    phase = .consumed
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    return (result, publish)
  }

  func authorizationLease() -> Data? {
    lock.lock(); defer { lock.unlock() }
    guard kind == .account, phase == .owned, !cancelRequested else { return nil }
    return IOSWalletBytes.tokenData(token)
  }

  var permitsAuthorization: Bool {
    lock.lock(); defer { lock.unlock() }
    return phase == .owned && !cancelRequested
  }

  /// Requests cancellation without racing a finish that already owns the C
  /// call. In that case the worker waits for finish, suppresses its output and
  /// acknowledges cleanup only afterwards.
  func requestCancellation() -> Bool {
    lock.lock()
    switch phase {
    case .owned:
      cancelRequested = true
      phase = .closing
      var owned = token
      withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      lock.unlock()
      defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let released = [UInt32(0), 5, 6].contains(cancelNative(owned))
      lock.lock(); releaseVerified = released; phase = .closed; lock.unlock()
      return released
    case .finishing:
      cancelRequested = true
      lock.unlock()
      return true
    case .closing:
      lock.unlock()
      return false
    case .consumed, .closed:
      let released = releaseVerified
      lock.unlock()
      return released
    }
  }

  func close() -> Bool {
    lock.lock()
    let finishing = phase == .finishing
    lock.unlock()
    if finishing { return false }
    return requestCancellation()
  }

  deinit { _ = requestCancellation() }
}

private enum IOSVaultReadIntent {
  case signingRoundReview(IOSNativeHandle<VaultNativeToken>)
  case signingRoundFinish(IOSSigningRoundLeaseOwner)
  case addressVerify(IOSAddressVerificationInput)
  case phrase(IOSPhraseOwner)
  case viewingInstall(IOSViewingInstallOwner)
  case networkEntry(IOSNativeHandle<VaultNativeToken>)
  case passphrase(IOSPassphraseContextOwner)
  /// Bound to the reveal id. Rust keeps no lease for this read, only its one-use
  /// reveal grant, which the reveal call, Lock or the next read ends.
  case pqReceiveAddress(IOSNativeHandle<VaultNativeToken>)
  /// The account QR with Quantum storage keys, bound to the reveal id like the address.
  case pqAccountQr(IOSNativeHandle<VaultNativeToken>)

  func closeHandle() {
    switch self {
    case .networkEntry(let handle), .signingRoundReview(let handle),
         .pqReceiveAddress(let handle), .pqAccountQr(let handle):
      handle.close()
    default: break
    }
  }
}

struct IOSSelectedReauthorizationRequest {
  let purpose: IOSSelectedReauthorizationPurpose
  let intent: Data
  let displayDetail: [String: Any]?
  let deadline: TimeInterval?
}

enum IOSSelectedWalletVerificationPurpose: UInt8 { case account = 8, networkSwitch = 9 }

struct IOSSelectedWalletVerificationRequest {
  let lease: Data
  let deadline: TimeInterval
  let isCurrent: () -> Bool
  let purpose: IOSSelectedWalletVerificationPurpose
  init(lease: Data, deadline: TimeInterval, isCurrent: @escaping () -> Bool,
       purpose: IOSSelectedWalletVerificationPurpose = .account) {
    self.lease = lease; self.deadline = deadline; self.isCurrent = isCurrent; self.purpose = purpose
  }
}

final class IOSViewingInstallOwner {
  private let lock = NSLock()
  private let cancelNative: (VaultNativeToken) -> UInt32
  private var token: VaultNativeToken
  private var closed = false

  init(_ token: inout VaultNativeToken, cancel: @escaping (VaultNativeToken) -> UInt32) {
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }

  private func takeToken() -> VaultNativeToken? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    let owned = token
    closed = true
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    return owned
  }

  func commit(_ body: (VaultNativeToken) -> UInt32) -> Bool {
    guard var owned = takeToken() else { return false }
    defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard body(owned) == 0 else {
      _ = cancelNative(owned)
      return false
    }
    return true
  }

  private func cancelOwned() -> Bool {
    guard var owned = takeToken() else { return true }
    defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return [UInt32(0), 2, 5].contains(cancelNative(owned))
  }

  @discardableResult
  func cancel() -> Bool { cancelOwned() }

  deinit {
    _ = cancel()
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
}

private final class IOSVaultStore {
  private let sessions: IOSVaultNativeSessions
  fileprivate let multiWallet: IOSMultiWalletStore

  init() {
    sessions = IOSDirectVaultSessions()
    multiWallet = IOSMultiWalletStore()
  }

  #if DEBUG
  private var fixtureKeychain: IOSVaultKeychain?
  private var fixtureExpectations: IOSVaultExpectations?
  private let network: IOSVaultNetwork = .mainnet

  init(
    testKeychain: IOSVaultKeychain,
    sessions: IOSVaultNativeSessions,
    expectations: IOSVaultExpectations,
    testMultiWallet: IOSMultiWalletStore? = nil
  ) {
    fixtureKeychain = testKeychain
    fixtureExpectations = expectations
    self.sessions = sessions
    multiWallet = testMultiWallet ?? IOSMultiWalletStore(
      roots: IOSWalletRootStore(keychain: testKeychain))
  }

  func removeConfirmed() -> Result<Void, IOSVaultFailure> {
    guard let keychain = fixtureKeychain, let expectations = fixtureExpectations else {
      return .failure(.storage)
    }
    return IOSVaultRemoval.perform(keychain: keychain, expectations: expectations, network: network)
  }

  /// Resumes only a creation transaction proven by the exact durable journal.
  /// Keychain presence may be interaction-required here; normal inventory still
  /// performs its fresh metadata inspection before custody can be used.
  func reconcilePendingCreation() throws {
    guard let keychain = fixtureKeychain, let expectations = fixtureExpectations else {
      throw IOSVaultFailure.storage
    }
    try IOSVaultStorage.withLock {
      guard let pending = try expectations.recoverCreationJournal() else { return }
      guard pending.network == network else { throw IOSVaultFailure.storage }
      let form = try expectations.readForm()
      let identities = try IOSVaultQueries.presentIdentities(keychain, network: network)
      let expected = IOSVaultIdentity.bound
      switch pending.state {
      case .prepared:
        guard form == nil, identities.isEmpty else { throw IOSVaultFailure.storage }
        try expectations.deleteCreation(pending)
      case .authorized:
        switch (form, identities) {
        case (nil, let present) where present.isEmpty:
          try expectations.deleteCreation(pending)
        case (nil, let present) where present == [expected]:
          try expectations.commitNew()
          guard try expectations.readForm() == .bound(network) else {
            throw IOSVaultFailure.storage
          }
          try expectations.deleteCreation(pending)
        case (.some(let currentForm), let present)
          where currentForm == .bound(network) && present == [expected]:
          try expectations.deleteCreation(pending)
        default: throw IOSVaultFailure.storage
        }
      }
    }
  }

  // Called inside the foreground commit gate. This context cannot present UI.
  func addConfirmed(_ buffer: IOSNativeVaultBuffer, viewing: IOSViewingInstallOwner) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    IOSVaultStorage.withLock { addConfirmedLocked(buffer, viewing: viewing) }
  }

  private func addConfirmedLocked(_ buffer: IOSNativeVaultBuffer, viewing: IOSViewingInstallOwner) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard let keychain = fixtureKeychain, let expectations = fixtureExpectations else {
      return .failure(.storage)
    }
    // Any canonical marker, pending creation or fixed Keychain identity is
    // occupied; creation never replaces an existing custody record.
    do {
      guard try expectations.readForm() == nil,
            try expectations.recoverCreationJournal() == nil,
            try IOSVaultQueries.presentIdentities(keychain, network: network).isEmpty
      else { return .failure(.alreadyExists) }
    } catch let failure as IOSVaultFailure { return .failure(failure) }
    catch { return .failure(.unavailable) }
    guard buffer.status == 0 else {
      switch buffer.status {
      case 1: return .failure(.invalidInput)
      case 3, 6: return .failure(.bindingMismatch)
      case 5: return .failure(.expired)
      case 24: return .failure(.backupMismatch)
      case 25: return .failure(.backupExhausted)
      default: return .failure(.native)
      }
    }
    return autoreleasepool {
      buffer.withBytes { bytes -> Result<IOSVaultReadResult, IOSVaultFailure> in
        guard bytes.count == IOSVaultQueries.payloadBytes,
              vault_custody_validate(bytes.baseAddress, bytes.count) == 0,
              sessions.networkStatus(bytes) == 0,
              let value = CFDataCreateWithBytesNoCopy(
                nil, bytes.baseAddress, bytes.count, kCFAllocatorNull
              ) else { return .failure(.corrupt) }
        let context = LAContext()
        context.interactionNotAllowed = true
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        // Fresh custody always uses the identity bound to this namespace network.
        guard let query = IOSVaultQueries.addition(value, context: context, identity: .bound) else {
          return .failure(.unavailable)
        }
        let viewingPreparedStatus = viewing.withToken {
          sessions.viewingInstallPrepare(
            $0, UnsafeBufferPointer(start: bytes.baseAddress, count: bytes.count))
        }
        guard viewingPreparedStatus == 0 else { return .failure(.storage) }
        let creationPrepared: IOSVaultPendingCreation
        let authorized: IOSVaultPendingCreation
        do {
          creationPrepared = try expectations.prepareCreation(network)
          authorized = try expectations.authorizeCreation(creationPrepared)
        } catch { return .failure(.storage) }
        let status = keychain.add(query)
        guard status == errSecSuccess else { return .failure(.keychain(status)) }
        do { try expectations.commitNew() }
        catch { return .failure(.storage) }
        do { try expectations.deleteCreation(authorized) }
        catch { return .failure(.storage) }
        return .success(.creationViewingPrepared(viewing))
      } ?? .failure(.native)
    }
  }

  #endif

  // The caller owns cancellation and the exact operation lifetime.
  // Never call the Keychain read under a gate lock.
  func useProtected(
    intent: IOSVaultReadIntent,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: @escaping () -> Bool,
    now: @escaping () -> TimeInterval,
    diagnostics: IOSPhraseDiagnosticTrace? = nil,
    authorizationIntent: Data = Data(),
    authorizationGrant: Data = Data()
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    func failed(_ failure: IOSVaultFailure, reason: String? = nil)
      -> Result<IOSVaultReadResult, IOSVaultFailure> {
      diagnostics?.fail(reason ?? failure.diagnosticReason)
      return .failure(failure)
    }
    diagnostics?.mark("protected-precheck")
    guard isCurrent() else { return failed(.cancelled) }
    switch intent {
    case .signingRoundReview, .addressVerify:
      // Review and address facts use the process viewing context and can never
      // fall through to a protected custody read.
      return failed(.native)
    default: break
    }
    let phrase: Bool
    if case .phrase = intent { phrase = true } else { phrase = false }
    return autoreleasepool {
      guard isCurrent() else { return failed(.cancelled) }
      diagnostics?.mark("protected-read")
      do {
        let readIntent: Data
        if case .networkEntry(let owner) = intent {
          guard let data = owner.withValue({ IOSWalletBytes.tokenData($0) }) else { return failed(.cancelled) }
          readIntent = data
        } else if case .passphrase(let owner) = intent {
          guard let token = owner.withSubmittedToken({ IOSWalletBytes.tokenData($0) }) else { return failed(.cancelled) }
          readIntent = token
        } else {
          readIntent = Data()
        }
        return try multiWallet.withSelectedPayload(
          current: isCurrent, readIntent: readIntent,
          authorizationIntent: authorizationIntent,
          authorizationGrant: authorizationGrant
        ) { payload in
          diagnostics?.mark("protected-postcheck")
          diagnostics?.mark("protected-payload")
          guard payload.count == IOSVaultQueries.payloadBytes,
                let pointer = payload.baseAddress else { return failed(.custodyCorrupt) }
          // Only the ephemeral selected-wallet payload enters the existing seed
          // validator. The protected multi-wallet root never reaches it.
          if case .signingRoundFinish = intent { diagnostics?.mark("signing-custody-validate") }
          let custodyStatus = vault_custody_validate(pointer, IOSVaultQueries.payloadBytes)
          switch custodyStatus {
          case 0: break
          case 1:
            diagnostics?.fail("corrupt", nativeStatus: custodyStatus)
            return failed(.custodyCorrupt)
          default:
            diagnostics?.fail("native", nativeStatus: custodyStatus)
            return failed(.native)
          }
      // The complete canonical Mainnet custody record passed. Phrase viewing
      // needs no derived account; other purposes use native-selected derivation.
      let targetEntry: Bool
      if case .networkEntry = intent { targetEntry = true } else { targetEntry = false }
      if !phrase && !targetEntry {
        if case .signingRoundFinish = intent { diagnostics?.mark("signing-network-status") }
        let networkStatus = sessions.networkStatus(
          UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        switch networkStatus {
        case 0: break
        case 11:
          diagnostics?.fail("network-mismatch", nativeStatus: networkStatus)
          return failed(.networkMismatch)

        case 1:
          diagnostics?.fail("corrupt", nativeStatus: networkStatus)
          return failed(.custodyCorrupt)
        default:
          diagnostics?.fail("native", nativeStatus: networkStatus)
          return failed(.native)
        }
      }
      guard isCurrent() else { return failed(.cancelled) }
      if case .networkEntry(let owner) = intent {
        guard admission.isCurrent(admissionTicket),
              let status = owner.withValue({ vault_network_switch_prepare($0, pointer, IOSVaultQueries.payloadBytes) })
        else { return failed(.cancelled) }
        guard isCurrent(), admission.isCurrent(admissionTicket) else { return failed(.cancelled) }
        switch status {
        case 0: return .success(.inventory(IOSVaultInventoryObservation(.locked, recoveryEligible: true)))
        case 2, 6, 15: return failed(.cancelled)
        case 4: return failed(.busy)
        case 5: return failed(.expired)
        case 11: return failed(.networkMismatch)
        case 9: return failed(.storage)
        case 1: return failed(.custodyCorrupt)
        default: return failed(.native)
        }
      }
      if case .viewingInstall(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else { return failed(.cancelled) }
        diagnostics?.mark("viewing-derive")
        let status = owner.withToken {
          sessions.viewingInstallPrepare(
            $0, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else { return failed(.cancelled) }
        switch status {
        case 0?:
          return .success(.viewingPrepared(
            owner, IOSVaultInventoryObservation(.locked, recoveryEligible: true)))
        case 2?: return failed(.cancelled)
        case 5?: return failed(.expired)
        case 11?: return failed(.networkMismatch)
        case 9?: return failed(.storage)
        case 14?, 15?: return failed(.unavailable)
        default: return failed(.native)
        }
      }
      if case .passphrase(let owner) = intent {
        guard admission.isCurrent(admissionTicket), isCurrent() else {
          return .failure(.cancelled)
        }
        let status = owner.prepare {
          sessions.preparePassphraseContext(
            $0, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }
        guard admission.isCurrent(admissionTicket), isCurrent() else {
          return .failure(.cancelled)
        }
        switch status {
        case 0?: return .success(.passphrasePrepared(owner))
        case 2?: return .failure(.cancelled)
        case 3?: return .failure(.custodyCorrupt)
        case 5?: return .failure(.expired)
        case 7?, 14?, 15?: return .failure(.unavailable)
        case 11?: return .failure(.networkMismatch)

        default: return .failure(.native)
        }
      }
      if case .signingRoundFinish(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else {
          diagnostics?.mark("signing-admission")
          diagnostics?.fail("cancelled")
          return .failure(.cancelled)
        }
        let finished: Result<IOSVaultReadResult, IOSVaultFailure>? = owner.withToken { lease in
          let protected = UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)
          diagnostics?.mark("signing-round-finish")
          var native = sessions.finishRound(lease, protected)
          defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
          guard native.status == 0 else {
            let failure: IOSVaultFailure
            switch native.status {
            case 3: failure = .custodyCorrupt
            case 5: failure = .expired
            case 11: failure = .networkMismatch
            case 21: failure = .oneTimeAddressVerificationDisabled
            case 22: failure = .unsupportedRequest
            case 23: failure = .unsupportedVersion
            default: failure = IOSVaultFailure.ownerFailure(native.status) ?? .native
            }
            diagnostics?.fail(failure.diagnosticReason, nativeStatus: native.status)
            return .failure(failure)
          }
          diagnostics?.mark("signing-response-handle")
          guard IOSSigningRoundCoordinator.validResponse(native.response) else {
            diagnostics?.fail("native", nativeStatus: 0)
            return .failure(.native)
          }
          diagnostics?.mark("signing-lifetime")
          guard let qrLifetime = IOSQrLifetime.capture(
            kind: native.lifetime_kind, remainingMs: native.remaining_ms, now: now()) else {
            diagnostics?.fail("native", nativeStatus: 0)
            return .failure(.native)
          }
          diagnostics?.mark("signing-admission")
          guard isCurrent(), admission.isCurrent(admissionTicket) else {
            diagnostics?.fail("native", nativeStatus: native.status)
            return .failure(.native)
          }
          owner.close()
          return .success(.signingRoundResponse(IOSNativeHandle(native.response), qrLifetime))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          diagnostics?.mark("signing-admission")
          diagnostics?.fail("cancelled")
          return .failure(.cancelled)
        }
        return finished ?? .failure(.cancelled)
      }
      let seedDisplay: ((UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult)?
      switch intent {
      case .pqReceiveAddress: seedDisplay = sessions.pqReceiveAddress
      case .pqAccountQr: seedDisplay = sessions.pqAccountQr
      default: seedDisplay = nil
      }
      if let seedDisplay {
        guard admission.isCurrent(admissionTicket), isCurrent() else { return failed(.cancelled) }
        // Rust reads the borrowed record only during this call, which uses up the
        // grant its read left; the selected payload owner erases it when this
        // closure returns.
        let display = IOSNativeVaultBuffer(seedDisplay(
          UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)))
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          display.close(); return failed(.cancelled)
        }
        guard display.status == 0 else {
          guard display.isEmptyAllocation else { display.close(); return failed(.native) }
          // 3 is another vault's record or a changed selection, never corrupt custody.
          switch display.status {
          case 4: return failed(.busy)
          case 7, 14, 15: return failed(.unavailable)
          default: return failed(IOSVaultFailure.ownerFailure(display.status) ?? .native)
          }
        }
        return display.publicResult(maximumBytes: 96 * 1024)
      }
      let result: VaultNativeFinishResult
      switch intent {
      case .phrase(let owner):
        guard admission.isCurrent(admissionTicket), isCurrent() else { return failed(.cancelled) }
        diagnostics?.mark("phrase-derive")
        let revealed = owner.withHandle { token in
          IOSPhraseWords.reveal(deadline: owner.deadline, now: now) { output in
            sessions.revealPhrase(token, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes), output)
          }
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let words)? = revealed { words.close() }
          return failed(.cancelled)
        }
        guard let revealed else { return failed(.cancelled) }
        if case .failure(let failure) = revealed { diagnostics?.fail(failure.diagnosticReason) }
        return revealed.map { .phrase($0) }
      case .addressVerify(let input):
        // The exact Rust address claim rejects a stale owner. Do not hold the
        // admission mutex through derivation or block main-thread cancellation.
        guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
        let verified: Result<IOSVaultReadResult, IOSVaultFailure>? = input.withInputs { token, candidate in
          var value = vault_custody_verify_address(token, candidate.baseAddress, candidate.count)
          defer { withUnsafeMutableBytes(of: &value) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
          return IOSAddressVerificationResult.accept(
            &value, expected: candidate, expectedNetwork: input.expectedNetwork).map { .address($0) }
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let result)? = verified { result.closePresentation() }
          return .failure(.cancelled)
        }
        return verified ?? .failure(.cancelled)
      case .signingRoundReview, .signingRoundFinish,
           .viewingInstall, .networkEntry, .passphrase, .pqReceiveAddress, .pqAccountQr:
        return .failure(.native)
      }
      let buffer = IOSNativeVaultBuffer(result)
      guard isCurrent() else { return .failure(.cancelled) }
          return buffer.publicResult()
        }
      } catch let failure as IOSVaultFailure {
        return failed(failure.custodyReadFailure)
      } catch {
        return failed(.storage)
      }
    }
  }

  func reviewSigningRound(
    token: VaultNativeToken,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
    var native = sessions.reviewRound(token)
    defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
    var binding = withUnsafeBytes(of: &native.review_binding) { Array($0) }
    withUnsafeMutableBytes(of: &native.review_binding) { IOSSharedSpendBytes.erase($0) }
    let buffer = IOSSigningRoundReviewBuffer(native)
    guard native.status == 0 else {
      let emptyBinding = binding.allSatisfy { $0 == 0 }
      binding.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) }
      guard emptyBinding, buffer.withBytes({ _ in true }) == nil else { return .failure(.storage) }
      switch native.status {
      case 2: return .failure(.cancelled)
      case 5: return .failure(.expired)
      case 7, 14, 15: return .failure(.unavailable)
      case 11: return .failure(.networkMismatch)
      case 13: return .failure(.resourceLimit)
      case 21: return .failure(.oneTimeAddressVerificationDisabled)
      case 22: return .failure(.unsupportedRequest)
      case 23: return .failure(.unsupportedVersion)
      default: return .failure(IOSVaultFailure.ownerFailure(native.status) ?? .native)
      }
    }
    guard IOSSharedSpendBytes.sameToken(native.review, token),
          let review = buffer.withBytes({ IOSSigningRoundReview(bytes: $0, binding: binding) }) ?? nil,
          let qrLifetime = IOSQrLifetime.capture(
            kind: native.lifetime_kind, remainingMs: native.remaining_ms,
            now: IOSMonotonicClock.now()),
          isCurrent(), admission.isCurrent(admissionTicket)
    else {
      binding.withUnsafeMutableBytes { IOSSharedSpendBytes.erase($0) }
      return .failure(.cancelled)
    }
    return .success(.signingRoundReview(review, qrLifetime))
  }

  func verifyAddress(
    input: IOSAddressVerificationInput,
    admission: IOSRustAdmission, admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
    let verified: Result<IOSVaultReadResult, IOSVaultFailure>? = input.withInputs { token, candidate in
      var value = vault_custody_verify_address(token, candidate.baseAddress, candidate.count)
      defer { withUnsafeMutableBytes(of: &value) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      return IOSAddressVerificationResult.accept(
        &value, expected: candidate, expectedNetwork: input.expectedNetwork).map { .address($0) }
    }
    guard isCurrent(), admission.isCurrent(admissionTicket) else {
      if case .success(let result)? = verified { result.closePresentation() }
      return .failure(.cancelled)
    }
    return verified ?? .failure(.cancelled)
  }
}

/// Serializes generic Rust dispatch with custody admission, and invalidates
/// queued calls and queued results from before a custody transition.
final class IOSRustAdmission {
  struct Ticket: Equatable { fileprivate let generation: UInt64 }
  private let lock = NSLock()
  private var generation: UInt64 = 0

  func ticket() -> Ticket {
    lock.lock()
    defer { lock.unlock() }
    return Ticket(generation: generation)
  }

  func isCurrent(_ ticket: Ticket) -> Bool { self.ticket() == ticket }

  func dispatch<T>(_ ticket: Ticket, _ body: () -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard ticket.generation == generation else { return nil }
    return body()
  }

  /// Serialize an optional policy transaction without cancelling existing work
  /// when its native idle admission returns busy before any mutation starts.
  func withPolicyBarrier<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body()
  }

  func transition<T>(_ body: () -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    generation &+= 1
    return body()
  }

  func transitionWithTicket<T>(_ body: (Ticket) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    generation &+= 1
    return body(Ticket(generation: generation))
  }
}

/// Temporary inactivity blocks new secret work. Only an explicitly admitted
/// selected-wallet authorization may remain behind the scene privacy cover.
/// Actual background always invalidates it.
final class IOSVaultLifetime {
  struct Ticket: Equatable {
    fileprivate let generation: UInt64
    fileprivate let id: UUID
    let deadline: TimeInterval?
  }

  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var active = false
  private var pending: Ticket?
  private let now: () -> TimeInterval
  private var cleanupPending = 0
  private var cleanupFault = false

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now) { self.now = now }

  var isBusy: Bool {
    lock.lock()
    defer { lock.unlock() }
    return pending != nil || cleanupPending != 0
  }

  var hasCleanupFault: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cleanupFault
  }

  var admissionFailure: IOSVaultFailure? {
    lock.lock()
    defer { lock.unlock() }
    if cleanupFault { return .storage }
    if pending != nil || cleanupPending != 0 { return .busy }
    return active ? nil : .inactive
  }

  func beginCleanup(_ ticket: Ticket) {
    lock.lock()
    cleanupPending += 1
    if pending == ticket { invalidateLocked() }
    lock.unlock()
  }

  func finishCleanup(released: Bool) {
    lock.lock()
    cleanupPending -= 1
    cleanupFault = cleanupFault || !released
    lock.unlock()
  }

  func latchCleanupFault() {
    lock.lock()
    cleanupFault = true
    lock.unlock()
  }

  func didBecomeActive() {
    lock.lock()
    active = true
    lock.unlock()
  }

  func reserve(deadline: TimeInterval? = nil) -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    guard active, pending == nil, cleanupPending == 0, !cleanupFault,
          deadline.map({ now() < $0 }) ?? true else { return nil }
    let ticket = Ticket(generation: generation, id: UUID(), deadline: deadline)
    pending = ticket
    return ticket
  }

  func willResignActive(preserveAdmittedOperation: Bool = false) {
    lock.lock()
    active = false
    if !preserveAdmittedOperation { invalidateLocked() }
    lock.unlock()
  }

  func didEnterBackground() {
    lock.lock()
    active = false
    invalidateLocked()
    lock.unlock()
  }

  func isCurrent(_ ticket: Ticket) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return currentFailureLocked(ticket) == nil
  }

  func currentFailure(_ ticket: Ticket) -> IOSVaultFailure? {
    lock.lock()
    defer { lock.unlock() }
    return currentFailureLocked(ticket)
  }

  private func currentFailureLocked(_ ticket: Ticket) -> IOSVaultFailure? {
    guard pending == ticket, generation == ticket.generation else { return .cancelled }
    guard let deadline = ticket.deadline else { return nil }
    return now() < deadline ? nil : .expired
  }

  func finishIfActive(_ ticket: Ticket) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return false }
    invalidateLocked()
    return true
  }

  // Only noninteractive storage or ownership commits run under this lock.
  // Keychain reads and phrase derivation stay outside for immediate cancellation.
  func commitIfActive<T>(_ ticket: Ticket, _ commit: () -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return nil }
    return commit()
  }

  func cancel(_ ticket: Ticket) {
    lock.lock()
    if pending == ticket { invalidateLocked() }
    lock.unlock()
  }

  func transferToUntimed(_ ticket: Ticket) -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return nil }
    generation &+= 1
    let transferred = Ticket(generation: generation, id: UUID(), deadline: nil)
    pending = transferred
    return transferred
  }

  private func invalidateLocked() {
    generation &+= 1
    pending = nil
  }
}

final class IOSVaultAnswers {
  private let lock = NSLock()
  private let restored: Bool
  private var live = true

  private init(restored: Void) {
    self.restored = true
  }

  static func createdDraft() -> IOSVaultAnswers {
    IOSVaultAnswers(UnsafeRawBufferPointer(start: nil, count: 0))!
  }

  static func restoredDraft() -> IOSVaultAnswers {
    IOSVaultAnswers(restored: ())
  }

  var additionMetadata: Data {
    lock.lock()
    defer { lock.unlock() }
    let origin: UInt8 = restored ? 2 : 1
    return (try? IOSWalletAdditionMetadata(
      origin: origin,
      setupMonth: IOSVaultSetupMonth.local()).bytes) ?? Data()
  }

  init?(_ source: UnsafeRawBufferPointer) {
    guard source.isEmpty else { return nil }
    restored = false
  }

  func confirm(_ token: VaultNativeToken) -> IOSNativeVaultBuffer {
    lock.lock()
    defer { live = false; lock.unlock() }
    guard live else {
      return IOSNativeVaultBuffer(VaultNativeFinishResult(
        status: 3, response: VaultMobileBuffer(data: nil, len: 0)))
    }
    return IOSNativeVaultBuffer(restored
      ? vault_custody_complete_restore(token)
      : vault_custody_complete_creation(token))
  }

  func withDraftAnswers<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    lock.lock()
    defer { lock.unlock() }
    guard live else { throw IOSVaultFailure.bindingMismatch }
    return try body(UnsafeBufferPointer(start: nil, count: 0))
  }

  func erase() {
    lock.lock()
    live = false
    lock.unlock()
  }
}

/// Stateless native scheduling adapter. All selection fences, attempt budgets
/// and completion receipts belong to the Rust viewing owner.
struct IOSSessionTransitions {
  enum Command: UInt32 {
    case fence = 1, claim = 2, step = 3, abandon = 4, failed = 5
    case closeRequest = 6, closeStep = 7, state = 8
    case admissionBegin = 9, admissionEnd = 10, cleanupFailed = 11, receipt = 12
  }
  enum Flag {
    static let lockPending: UInt32 = 1
    static let inFlight: UInt32 = 2
    static let lockFailed: UInt32 = 4
    static let closePending: UInt32 = 8
    static let switching: UInt32 = 16
    static let cleanupFault: UInt32 = 32
  }
  typealias Report = (UInt32, UInt64, UInt64) -> VaultSessionTransitionResult
  private let report: Report
  private let milliseconds: () -> UInt64?

  init(report: @escaping Report = { vault_session_transition($0, $1, $2) },
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
    self.report = report
    milliseconds = {
      let value = now() * 1_000
      guard value.isFinite, value >= 0, value < Double(UInt64.max) else { return nil }
      return UInt64(value)
    }
  }

  static func unavailable() -> VaultSessionTransitionResult {
    VaultSessionTransitionResult(status: 9, flags: Flag.lockPending | Flag.cleanupFault,
      ticket: 0, revision: 0, generation: 0, wallet_epoch: 0, changed: 0, reserved: 0)
  }

  func call(_ command: Command, ticket: UInt64 = 0) -> VaultSessionTransitionResult {
    guard let now = milliseconds() else { return Self.unavailable() }
    let result = report(command.rawValue, now, ticket)
    let validTicket: Bool
    if result.status == 0 {
      switch command {
      case .claim, .closeRequest, .admissionBegin: validTicket = result.ticket != 0
      case .step, .closeStep, .receipt: validTicket = ticket != 0 && result.ticket == ticket
      default: validTicket = true
      }
    } else { validTicket = true }
    guard [UInt32(0), 1, 2, 4, 5, 9, 15].contains(result.status),
          result.flags & ~UInt32(63) == 0, result.reserved == 0,
          result.changed <= 1, result.ticket <= UInt64(Int64.max), validTicket else {
      // An unknown transport result is not an exact cleanup acknowledgement.
      _ = report(Command.cleanupFailed.rawValue, now, 0)
      return Self.unavailable()
    }
    return result
  }

  func state() -> VaultSessionTransitionResult { call(.state) }
  func claim() throws -> UInt64? {
    let result = call(.claim)
    if result.status == 4, result.ticket == 0 { return nil }
    guard result.status == 0, result.ticket != 0 else {
      if result.status == 0 || result.status == 4 { _ = call(.cleanupFailed) }
      throw IOSVaultFailure.storage
    }
    return result.ticket
  }
  func isCurrent(_ ticket: UInt64) -> Bool {
    let receipt = call(.receipt, ticket: ticket)
    return receipt.status == 0 && receipt.ticket == ticket
  }
}

protocol IOSVaultNativeSessions {
  func sessionTransition(_ command: UInt32, nowMs: UInt64, ticket: UInt64) -> VaultSessionTransitionResult
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func beginPhrase() -> VaultPhraseBeginResult
  func viewingInstallBegin() -> VaultViewingInstallResult
  func viewingInstallPrepare(_ install: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func viewingInstallCommit(_ install: VaultNativeToken) -> UInt32
  func viewingInstallCancel(_ install: VaultNativeToken) -> UInt32
  func viewingInvalidate() -> UInt32
  func networkWalletRemoved() -> UInt32
  func viewingStatus() -> UInt32
  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32
  func abortDraft(_ token: VaultNativeToken) -> UInt32
  func cancelHandle(_ handle: VaultNativeToken) -> UInt32
  func reset() -> Bool
  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultQrLifetimeLeaseResult
  func finishAccountExport(_ lease: VaultNativeToken) -> VaultNativeFinishResult
  func cancelAccountExport(_ lease: VaultNativeToken) -> UInt32
  func renderAccount(_ pairing: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult
  func beginPassphraseContext() -> VaultPassphraseContextBeginResult
  func submitPassphraseContext(
    _ context: VaultNativeToken, _ first: UnsafeBufferPointer<UInt8>,
    _ confirmation: UnsafeBufferPointer<UInt8>
  ) -> UInt32
  func preparePassphraseContext(_ context: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func commitPassphraseContext(_ context: VaultNativeToken) -> UInt32
  func cancelPassphraseContext(_ context: VaultNativeToken) -> UInt32
  func passphraseContextStatus() -> VaultPassphraseContextStateResult
  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult
  func approveRound(_ review: VaultNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> VaultRoundLeaseResult
  func finishRound(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultRoundResponseResult
  func rollbackRound(_ lease: VaultNativeToken) -> VaultNativeRollbackResult
  func redisplayRound(_ response: VaultRoundResponseHandle) -> VaultRoundDisplayResult
  func responseFrameRound(_ response: VaultRoundResponseHandle, _ index: UInt32) -> VaultRoundFrameResult
  func pqReceiveAddress(_ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult
  func pqAccountQr(_ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult
}

/// Direct native custody ABI for sessions that do not substitute it.
extension IOSVaultNativeSessions {
  func sessionTransition(_ command: UInt32, nowMs: UInt64, ticket: UInt64) -> VaultSessionTransitionResult {
    vault_session_transition(command, nowMs, ticket)
  }
  func rollbackRound(_ lease: VaultNativeToken) -> VaultNativeRollbackResult { vault_round_rollback(lease) }
  func viewingInstallBegin() -> VaultViewingInstallResult { vault_viewing_install_begin() }
  func viewingInstallPrepare(_ install: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    vault_custody_viewing_install_prepare(install, protected.baseAddress, protected.count)
  }
  func viewingInstallCommit(_ install: VaultNativeToken) -> UInt32 { vault_viewing_install_commit(install) }
  func viewingInstallCancel(_ install: VaultNativeToken) -> UInt32 { vault_viewing_install_cancel(install) }
  func viewingInvalidate() -> UInt32 { vault_viewing_invalidate() }
  func networkWalletRemoved() -> UInt32 { vault_network_wallet_removed() }
  func viewingStatus() -> UInt32 { vault_viewing_status() }
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    vault_custody_network_status(protected.baseAddress, protected.count)
  }
  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult {
    vault_custody_round_review(review)
  }
  func approveRound(_ review: VaultNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> VaultRoundLeaseResult {
    vault_round_approve(review, binding.baseAddress, binding.count)
  }
  func finishRound(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultRoundResponseResult {
    vault_custody_round_finish(lease, protected.baseAddress, protected.count)
  }
  func redisplayRound(_ response: VaultRoundResponseHandle) -> VaultRoundDisplayResult {
    vault_round_redisplay(response)
  }
  func responseFrameRound(_ response: VaultRoundResponseHandle, _ index: UInt32) -> VaultRoundFrameResult {
    vault_round_response_frame(response, index)
  }

  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultQrLifetimeLeaseResult {
    vault_custody_export_begin(kind.rawValue, intent.baseAddress, intent.count)
  }
  func finishAccountExport(_ lease: VaultNativeToken) -> VaultNativeFinishResult {
    vault_custody_export_finish(lease)
  }
  func cancelAccountExport(_ lease: VaultNativeToken) -> UInt32 {
    vault_custody_export_cancel(lease)
  }
  func renderAccount(_ pairing: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult {
    vault_custody_render_account(pairing.baseAddress, pairing.count)
  }
  func pqReceiveAddress(_ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    vault_custody_pq_receive_address(protected.baseAddress, protected.count)
  }
  func pqAccountQr(_ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    vault_custody_pq_account_qr(protected.baseAddress, protected.count)
  }
  func beginPassphraseContext() -> VaultPassphraseContextBeginResult { vault_passphrase_context_begin() }
  func submitPassphraseContext(
    _ context: VaultNativeToken, _ first: UnsafeBufferPointer<UInt8>,
    _ confirmation: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    vault_passphrase_context_submit(
      context, first.baseAddress, first.count, confirmation.baseAddress, confirmation.count)
  }
  func preparePassphraseContext(
    _ context: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    vault_custody_passphrase_context_prepare(context, protected.baseAddress, protected.count)
  }
  func commitPassphraseContext(_ context: VaultNativeToken) -> UInt32 { vault_passphrase_context_commit(context) }
  func cancelPassphraseContext(_ context: VaultNativeToken) -> UInt32 { vault_passphrase_context_cancel(context) }
  func passphraseContextStatus() -> VaultPassphraseContextStateResult { vault_passphrase_context_status() }
}

private struct IOSDirectVaultSessions: IOSVaultNativeSessions {
  func beginPhrase() -> VaultPhraseBeginResult { vault_phrase_reveal_begin() }
  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    vault_custody_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func abortDraft(_ token: VaultNativeToken) -> UInt32 { vault_custody_abort(token) }
  func cancelHandle(_ handle: VaultNativeToken) -> UInt32 { vault_native_cancel_handle(handle) }
  func reset() -> Bool { IOSNativeOwner.reset() }
}

/// A versioned reveal identity; this does not authorize a key read.
struct IOSAccountReveal {
  static func parse(_ arguments: Any?) -> String? {
    guard let source = arguments as? [String: Any], Set(source.keys) == ["version", "id"],
          let version = source["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: version.objCType)),
          version.int64Value == 1, let id = source["id"] as? String,
          id.utf8.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { return nil }
    return id
  }

  static func intentBytes(_ id: String) -> [UInt8]? {
    guard id.utf8.count == 64,
          id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
    var result = [UInt8]()
    result.reserveCapacity(32)
    var index = id.startIndex
    while index < id.endIndex {
      let end = id.index(index, offsetBy: 2)
      guard let byte = UInt8(id[index..<end], radix: 16) else { return nil }
      result.append(byte)
      index = end
    }
    return result.count == 32 ? result : nil
  }
}

/// Retains a cancelled reveal until its exact-id hidden-frame acknowledgement
/// and native cleanup have both completed. Different ids cannot join cleanup.
final class IOSAccountCleanup {
  private var id: String?
  private var outcome: Result<Void, IOSVaultFailure>?
  private var waiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  var isBusy: Bool { id != nil }

  func reserve(_ id: String) {
    precondition(self.id == nil)
    self.id = id
  }
  @discardableResult
  func join(_ id: String, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    guard self.id == id else { return false }
    if let outcome {
      self.id = nil
      self.outcome = nil
      completion(outcome)
    } else { waiters.append(completion) }
    return true
  }
  func finish(_ id: String, _ outcome: Result<Void, IOSVaultFailure>) {
    guard self.id == id, self.outcome == nil else { return }
    if waiters.isEmpty { self.outcome = outcome; return }
    let callbacks = waiters
    self.id = nil
    waiters.removeAll()
    callbacks.forEach { $0(outcome) }
  }
}

/// Native UI calls only these purpose-specific methods. No channel exposes this
/// coordinator, a Keychain context, confirmed plaintext or recovery answers.
final class IOSVaultCoordinator {
  typealias SelectedReauthorizationHandler = (
    IOSSelectedReauthorizationRequest,
    @escaping (Result<Data, IOSVaultFailure>) -> Void
  ) -> Void
  typealias SelectedVerificationHandler = (
    IOSSelectedWalletVerificationRequest,
    @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Void
  typealias Completion = (Result<IOSVaultDisplayBuffer?, IOSVaultFailure>) -> Void
  typealias PhraseCompletion = (Result<IOSPhraseWords, IOSVaultFailure>) -> Void
  typealias AddressCompletion = (Result<IOSAddressVerificationResult, IOSVaultFailure>) -> Void
  typealias SigningRoundReviewCompletion = (Result<(IOSSigningRoundReview, IOSQrLifetime), IOSVaultFailure>) -> Void
  typealias SigningRoundFinishCompletion = (IOSSigningRoundFinishOutcome) -> Void
  typealias SigningRoundRedisplayCompletion = (Result<(IOSSigningRoundMetadata, IOSQrLifetime), IOSVaultFailure>) -> Void
  typealias AccountExportCompletion = (Result<(IOSVaultDisplayBuffer?, IOSQrLifetime), IOSVaultFailure>) -> Void
  private typealias NativeCompletion = (Result<IOSVaultReadResult, IOSVaultFailure>) -> Void

  private enum Intent {
    case create(VaultNativeToken, IOSVaultAnswers, IOSViewingInstallOwner)
    case read(IOSVaultReadIntent)
    case exportAccount(IOSAccountExportOwner)
    case inspect
  }

  private enum ViewingBootstrapState {
    case unattempted
    case retryRequired(IOSVaultFailure)
    case ready
    case invalidated
  }

  private final class Custody {
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    let ownsRoot: Bool
    init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use, ownsRoot: Bool) {
      self.owner = owner; self.use = use; self.ownsRoot = ownsRoot
    }
    var isCurrent: Bool { use.isCurrent }
    func close(released: Bool) {
      precondition(Thread.isMainThread)
      if !released { use.block() }
      if ownsRoot { owner.close() }
      use.close()
    }
  }

  private final class Operation {
    enum ResponseStage { case raw, rendering, display }
    let ticket: IOSVaultLifetime.Ticket
    let intent: Intent
    let custody: Custody
    var completion: NativeCompletion?
    var timer: DispatchWorkItem?
    var ready: Result<IOSVaultReadResult, IOSVaultFailure>?
    var response: IOSVaultReadResult?
    var passphraseAttempt: PassphraseAttempt?
    let diagnostics: IOSPhraseDiagnosticTrace?
    var delivered = false
    var responseStage = ResponseStage.raw
    var selectedGrantCleanupPending = false
    var phraseRead: (() -> Void)?
    var cancelPhraseRead: (() -> Void)?
    var accountAuthorizationPending = false
    var deferredRetirement: (failure: IOSVaultFailure?, invalidateViewing: Bool)?

    init(ticket: IOSVaultLifetime.Ticket, intent: Intent, custody: Custody,
         diagnostics: IOSPhraseDiagnosticTrace? = nil,
         completion: @escaping NativeCompletion) {
      self.ticket = ticket
      self.intent = intent
      self.custody = custody
      self.completion = completion
      self.diagnostics = diagnostics
    }
  }

  private final class PassphraseAttempt {
    let id = UUID()
    let deadline: TimeInterval
    private let lock = NSLock()
    private var active = true
    var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
    var timer: DispatchWorkItem?

    init(deadline: TimeInterval, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
      self.deadline = deadline
      self.completion = completion
    }

    func isCurrent(now: () -> TimeInterval) -> Bool {
      lock.lock(); defer { lock.unlock() }
      return active && now() < deadline
    }

    func cancel() {
      lock.lock(); active = false; lock.unlock()
      timer?.cancel()
    }
  }

  private final class PhraseDisplay {
    let ticket: IOSVaultLifetime.Ticket
    let owner: IOSPhraseOwner
    let words: IOSPhraseWords
    let custody: Custody

    init(ticket: IOSVaultLifetime.Ticket, owner: IOSPhraseOwner,
         words: IOSPhraseWords, custody: Custody) {
      self.ticket = ticket
      self.owner = owner
      self.words = words
      self.custody = custody
    }
  }

  private let lifetime: IOSVaultLifetime
  private let now: () -> TimeInterval
  private let admission: IOSRustAdmission
  let storageGate: IOSVaultStorageGate
  private var boundStorageOwner: IOSVaultStorageGate.Owner?
  private let store: IOSVaultStore
  private let sessions: IOSVaultNativeSessions
  private let worker = DispatchQueue(label: "com.keplr.vizor.vault.protected-vault")
  // Native queue resources only: Rust may finish close before its queued main
  // callback delivers the OS cleanup continuation. No session authority lives here.
  private let closeCallbackLock = NSLock()
  private var closeCallbackWork = 0
  private var operation: Operation?
  private var phraseDisplay: PhraseDisplay?
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var inactiveResetAttempted = false
  // Coalesces duplicate OS background callbacks only. Rust's opaque close id
  // owns admission, deadline, currentness and the actual close receipt.
  private var backgroundCloseAttempted = false
  private var retiringPhraseId: String?
  private var retiringPassphraseId: String?
  private var viewingBootstrap: ViewingBootstrapState = .unattempted
  private final class NetworkActivation {
    let target: IOSVaultNetwork
    let owner: IOSVaultStorageGate.Owner
    let sourceEpoch: UInt64
    let selectionSession: IOSWalletSelectionSession
    let current: () -> Bool
    let deadline: TimeInterval
    var token: VaultNativeToken?
    var generation: IOSWalletBytes?
    init(
      target: IOSVaultNetwork,
      owner: IOSVaultStorageGate.Owner,
      epoch: UInt64,
      selectionSession: IOSWalletSelectionSession,
      current: @escaping () -> Bool,
      deadline: TimeInterval
    ) {
      self.target = target; self.owner = owner; sourceEpoch = epoch
      self.selectionSession = selectionSession; self.current = current; self.deadline = deadline
    }
    func clearToken() {
      if token != nil { withUnsafeMutableBytes(of: &token!) { IOSSharedSpendBytes.erase($0) } }
      token = nil
    }
    deinit { clearToken() }
  }
  private var networkActivation: NetworkActivation?
  private var selectedReauthorization: SelectedReauthorizationHandler?
  private var selectedVerification: SelectedVerificationHandler?
  private static let passphraseActionBudget: TimeInterval = 120

  init(admission: IOSRustAdmission, storageGate: IOSVaultStorageGate = .process,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
    self.admission = admission
    self.storageGate = storageGate
    self.now = now
    lifetime = IOSVaultLifetime(now: now)
    store = IOSVaultStore()
    sessions = IOSDirectVaultSessions()
  }

  #if DEBUG
  private var creationReconciled = true
  private var beforeCreateCommit: (() -> Void)?
  private var beforeReviewScanAdoption: (() -> Void)?
  private var beforeAddressDelivery: (() -> Void)?
  private var capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)?

  init(testKeychain: IOSVaultKeychain, testExpectations: IOSVaultExpectations,
       admission: IOSRustAdmission = IOSRustAdmission(),
       storageGate: IOSVaultStorageGate = IOSVaultStorageGate(),
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       sessions: IOSVaultNativeSessions? = nil, beforeCreateCommit: (() -> Void)? = nil,
       beforeReviewScanAdoption: (() -> Void)? = nil,
       beforeAddressDelivery: (() -> Void)? = nil,
       capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)? = nil,
       testMultiWallet: IOSMultiWalletStore? = nil) {
    self.admission = admission
    self.storageGate = storageGate
    self.now = now
    lifetime = IOSVaultLifetime(now: now)
    let nativeSessions = sessions ?? IOSDirectVaultSessions()
    self.sessions = nativeSessions
    self.beforeCreateCommit = beforeCreateCommit
    self.beforeReviewScanAdoption = beforeReviewScanAdoption
    self.beforeAddressDelivery = beforeAddressDelivery
    self.capturePassphraseAttemptDelivery = capturePassphraseAttemptDelivery
    store = IOSVaultStore(
      testKeychain: testKeychain, sessions: nativeSessions,
      expectations: testExpectations, testMultiWallet: testMultiWallet)
    creationReconciled = reconcileFixtureCreationAtStartup()
  }

  @discardableResult
  private func reconcileFixtureCreationAtStartup() -> Bool {
    let owner: IOSVaultStorageGate.Owner
    do { owner = try storageGate.reserveOwner() }
    catch { return false }
    do {
      let use = try owner.acquireUse()
      defer { use.close(); owner.close() }
      do { try store.reconcilePendingCreation(); return true }
      catch { use.block(); return false }
    } catch {
      owner.block(); owner.close()
      return false
    }
  }

  #endif

  var sessionTransitions: IOSSessionTransitions {
    IOSSessionTransitions(report: { self.sessions.sessionTransition($0, nowMs: $1, ticket: $2) }, now: now)
  }
  var isBusy: Bool {
    lifetime.isBusy || hasCloseCallbackWork ||
      sessionTransitions.state().flags & IOSSessionTransitions.Flag.closePending != 0 ||
      networkActivation != nil
  }
  private var hasCloseCallbackWork: Bool {
    closeCallbackLock.lock(); defer { closeCallbackLock.unlock() }
    return closeCallbackWork != 0
  }
  private func retainCloseCallback() {
    closeCallbackLock.lock(); defer { closeCallbackLock.unlock() }
    closeCallbackWork += 1
  }
  private func releaseCloseCallback() {
    closeCallbackLock.lock(); defer { closeCallbackLock.unlock() }
    precondition(closeCallbackWork > 0)
    closeCallbackWork -= 1
  }
  var hasCleanupFault: Bool {
    let state = sessionTransitions.state()
    return lifetime.hasCleanupFault || storageGate.hasCleanupFault || state.status != 0 ||
      state.flags & IOSSessionTransitions.Flag.cleanupFault != 0
  }

  func installSelectedReauthorization(_ handler: @escaping SelectedReauthorizationHandler) {
    precondition(Thread.isMainThread)
    selectedReauthorization = handler
  }

  func installSelectedVerification(_ handler: @escaping SelectedVerificationHandler) {
    precondition(Thread.isMainThread)
    selectedVerification = handler
  }

  private func selectedReauthorizationRequest(
    for intent: IOSVaultReadIntent,
    deadline: TimeInterval?
  ) -> IOSSelectedReauthorizationRequest? {
    func request(_ purpose: IOSSelectedReauthorizationPurpose, _ token: VaultNativeToken,
                 detail: [String: Any]? = nil) -> IOSSelectedReauthorizationRequest? {
      guard withUnsafeBytes(of: token, { $0.contains { $0 != 0 } }) else { return nil }
      return IOSSelectedReauthorizationRequest(
        purpose: purpose, intent: purpose.intent(token: token),
        displayDetail: detail, deadline: deadline)
    }
    let purpose: IOSSelectedReauthorizationPurpose
    let selected: IOSSelectedReauthorizationRequest?
    switch intent {
    case .signingRoundFinish(let owner):
      purpose = .signingRoundFinish
      selected = owner.withToken { request(purpose, $0, detail: owner.pinDisplayDetail) } ?? nil
    case .phrase(let owner):
      purpose = .phrase
      selected = owner.withHandle { request(purpose, $0) } ?? nil
    case .pqReceiveAddress(let owner):
      purpose = .pqReceiveAddress
      selected = owner.withValue { request(purpose, $0) } ?? nil
    case .pqAccountQr(let owner):
      purpose = .pqAccountQr
      selected = owner.withValue { request(purpose, $0) } ?? nil
    default: return nil
    }
    return selected ?? IOSSelectedReauthorizationRequest(
      purpose: purpose, intent: Data(), displayDetail: nil, deadline: deadline)
  }

  /// Returns whether this exact phrase read or display is still owned.
  func phrasePresentationIsCurrent(id: String) -> Bool {
    precondition(Thread.isMainThread)
    if let display = phraseDisplay, display.owner.id == id,
       display.custody.isCurrent, lifetime.isCurrent(display.ticket) {
      return true
    }
    guard let operation, case .read(.phrase(let owner)) = operation.intent,
          owner.id == id, operation.custody.isCurrent,
          lifetime.isCurrent(operation.ticket) else { return false }
    return true
  }

  /// Presentation owners lend their exact root only during synchronous admission.
  /// Accepted operations capture a counted use before native begin or enqueue.
  func withStorageOwner<T>(_ owner: IOSVaultStorageGate.Owner, _ body: () -> T) -> T {
    precondition(Thread.isMainThread)
    let previous = boundStorageOwner
    boundStorageOwner = owner
    defer { boundStorageOwner = previous }
    return body()
  }

  private func captureCustody() throws -> Custody {
    precondition(Thread.isMainThread)
    let custody: Custody
    if let owner = boundStorageOwner {
      guard owner.belongs(to: storageGate) else { throw IOSVaultFailure.cancelled }
      custody = Custody(owner: owner, use: try owner.acquireUse(), ownsRoot: false)
    } else {
      let owner = try storageGate.reserveOwner()
      do { custody = Custody(owner: owner, use: try owner.acquireUse(), ownsRoot: true) }
      catch { owner.close(); throw error }
    }
    #if DEBUG
    guard !creationReconciled else { return custody }
    do {
      try store.reconcilePendingCreation()
      creationReconciled = true
    } catch {
      custody.close(released: false)
      throw IOSVaultFailure.storage
    }
    #endif
    return custody
  }

  private func latchCleanupFault(_ custody: Custody? = nil) {
    viewingBootstrap = .invalidated
    _ = sessions.viewingInvalidate()
    lifetime.latchCleanupFault()
    custody?.use.block()
    operation?.custody.use.block()
    boundStorageOwner?.block()
  }

  /// Stage a target namespace under the existing custody root. The old network
  /// and its viewing identity remain selected until the final native commit.
  func switchNetwork(
    _ target: IOSVaultNetwork,
    expectedSelectionSession: IOSWalletSelectionSession,
    current: @escaping () -> Bool,
    diagnostics: IOSPhraseDiagnosticTrace? = nil,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard target != .selected else { completion(.failure(.invalidInput)); return }
    do {
      guard current(), try store.multiWallet.selectionSession() == expectedSelectionSession else {
        throw IOSVaultFailure.cancelled
      }
    } catch {
      completion(.failure((error as? IOSVaultFailure) ?? .storage)); return
    }
    guard !isBusy, !hasCleanupFault, lifetime.admissionFailure == nil else { completion(.failure(.busy)); return }
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .busy)); return }
    diagnostics?.mark("inventory")
    let scope = NetworkActivation(
      target: target, owner: root, epoch: vault_network_state().epoch,
      selectionSession: expectedSelectionSession, current: current, deadline: now() + 120)
    networkActivation = scope
    let use: IOSVaultStorageGate.Use
    do { use = try root.acquireUse() }
    catch { networkActivation = nil; root.close(); completion(.failure(.busy)); return }
    let currentStore = store
    let targetStore = store
    worker.async {
      let staged: Result<(IOSVaultInventoryObservation, IOSWalletBytes), IOSVaultFailure>
      do {
        if !use.isCurrent || !scope.current() { throw IOSVaultFailure.cancelled }
        // Bind the current base cache to metadata read by native code only.
        let source = currentStore.multiWallet.observation()
        if source.state == .locked && self.sessions.viewingStatus() == 0 {
          guard try currentStore.multiWallet.selectionSession() == scope.selectionSession else {
            throw IOSVaultFailure.cancelled
          }
          let binding = try currentStore.multiWallet.selectedBinding()
          let status = binding.withBytes {
            vault_network_bind_current($0.baseAddress, $0.count)
          }
          guard status == 0 else { throw IOSVaultFailure.unavailable }
        }
        guard source.state == .locked, self.sessions.viewingStatus() == 0 else { throw IOSVaultFailure.custodyCorrupt }
        guard try currentStore.multiWallet.selectionSession() == scope.selectionSession else {
          throw IOSVaultFailure.cancelled
        }
        staged = .success((source, try currentStore.multiWallet.selectedBinding()))
      } catch { staged = .failure((error as? IOSVaultFailure) ?? .storage) }
      DispatchQueue.main.async {
        use.close()
        guard self.networkActivation === scope else { return }
        let finish: (Result<Void, IOSVaultFailure>) -> Void = { outcome in
          self.finishNetworkActivation(scope, outcome: outcome, diagnostics: diagnostics, completion: completion)
        }
        guard scope.owner.isCurrent, scope.current(), self.lifetime.admissionFailure == nil,
              self.now() < scope.deadline, vault_network_state().epoch == scope.sourceEpoch else {
          finish(.failure(.cancelled)); return
        }
        let observation: IOSVaultInventoryObservation
        do { let value = try staged.get(); observation = value.0; scope.generation = value.1 }
        catch { finish(.failure((error as? IOSVaultFailure) ?? .storage)); return }
        guard let generation = scope.generation else { finish(.failure(.storage)); return }
        func beginTarget() {
          guard self.networkActivation === scope, scope.current(), scope.owner.isCurrent,
                self.now() < scope.deadline else { finish(.failure(.cancelled)); return }
          // LocalAuthentication may finish before the scene's active callback.
          // Keep the original owner/deadline; target custody starts on return.
          if self.lifetime.admissionFailure == .inactive {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: beginTarget)
            return
          }
          var authorization = scope.token.map { token in withUnsafeBytes(of: token) { Data($0) } } ?? Data()
          defer { authorization.resetBytes(in: authorization.startIndex..<authorization.endIndex) }
          var begun = generation.withBytes { binding in
            authorization.withUnsafeBytes { proof in
              vault_network_switch_begin(target.rawValue, binding.baseAddress, binding.count,
                proof.isEmpty ? nil : proof.bindMemory(to: UInt8.self).baseAddress, proof.count)
            }
          }
          defer { withUnsafeMutableBytes(of: &begun.token) { IOSSharedSpendBytes.erase($0) } }
          guard begun.status == 0 else { finish(.failure(begun.status == 4 ? .busy : .native)); return }
          scope.clearToken()
          scope.token = begun.token
          if begun.requires_read == 0 { finish(.success(())); return }
          guard observation.state == .locked, let ticket = self.lifetime.reserve(deadline: scope.deadline) else {
            finish(.failure(.busy)); return
          }
          let custody: Custody
          do { custody = Custody(owner: root, use: try root.acquireUse(), ownsRoot: false) }
          catch { self.lifetime.cancel(ticket); finish(.failure(.busy)); return }
          self.read(ticket: ticket, intent: .networkEntry(IOSNativeHandle(begun.token)), custody: custody,
            admissionTicket: self.admission.ticket(), diagnostics: diagnostics, protectedStore: targetStore) { result in
            switch result {
            case .success(.inventory): finish(.success(()))
            case .failure(let failure): finish(.failure(failure))
            default: finish(.failure(.native))
            }
          }
        }
        guard target == .testnet else { beginTarget(); return }
        guard let authorize = self.selectedVerification else { finish(.failure(.unavailable)); return }
        var challenge = generation.withBytes { vault_network_authorization_begin($0.baseAddress, $0.count) }
        defer { withUnsafeMutableBytes(of: &challenge.token) { IOSSharedSpendBytes.erase($0) } }
        guard challenge.status == 0 else { finish(.failure(challenge.status == 4 ? .busy : .native)); return }
        scope.token = challenge.token
        let request = IOSSelectedWalletVerificationRequest(
          lease: IOSWalletBytes.tokenData(challenge.token), deadline: scope.deadline,
          isCurrent: { [weak self] in
            guard let self else { return false }
            return self.networkActivation === scope && scope.current() && scope.owner.isCurrent &&
              self.now() < scope.deadline
          }, purpose: .networkSwitch)
        authorize(request) { outcome in
          guard self.networkActivation === scope else { return }
          switch outcome {
          case .success: beginTarget()
          case .failure(let failure): finish(.failure(failure))
          }
        }
      }
    }
  }

  private func finishNetworkActivation(_ scope: NetworkActivation, outcome: Result<Void, IOSVaultFailure>,
                                       diagnostics: IOSPhraseDiagnosticTrace?, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard networkActivation === scope else { return }
    var outcome = outcome
    if case .success = outcome {
      do {
        guard scope.owner.isCurrent, scope.current(), lifetime.admissionFailure == nil,
              now() < scope.deadline,
              vault_network_state().epoch == scope.sourceEpoch, var token = scope.token,
              let generation = scope.generation else { throw IOSVaultFailure.cancelled }
        defer { withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) } }
        let targetStore = store
        let observed = targetStore.multiWallet.observation()
        guard observed.state == .locked else { throw IOSVaultFailure.custodyCorrupt }
        var tokenBytes = withUnsafeBytes(of: &token) { Data($0) }
        defer { tokenBytes.resetBytes(in: 0..<tokenBytes.count) }
        let binding = try targetStore.multiWallet.selectedBinding(networkToken: tokenBytes)
        guard binding.withBytes({ proposed in
          generation.withBytes { $0.elementsEqual(proposed) }
        }) else { throw IOSVaultFailure.custodyCorrupt }
        let status = admission.transition { vault_network_switch_commit(token) }
        guard status == 0 else { throw status == 4 ? IOSVaultFailure.busy : IOSVaultFailure.native }
        scope.clearToken()
        viewingBootstrap = .ready
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
    }
    if var token = scope.token {
      defer { withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) } }
      let status = admission.transition { vault_network_switch_cancel(token) }
      if ![UInt32(0), 2, 6].contains(status) { scope.owner.block(); outcome = .failure(.storage) }
    }
    scope.clearToken()
    scope.generation?.erase()
    scope.generation = nil
    if case .failure(let failure) = outcome, [.custodyMissing, .custodyCorrupt, .storage, .networkMismatch].contains(failure) {
      viewingBootstrap = .invalidated
      if sessions.viewingInvalidate() != 0 { scope.owner.block(); outcome = .failure(.storage) }
    }
    if case .failure(let failure) = outcome, diagnostics?.wire == nil { diagnostics?.fail(failure.diagnosticReason) }
    networkActivation = nil
    scope.owner.close()
    completion(outcome)
  }

  /// Metadata inventory never prompts. A supported stored vault is published
  /// as locked only after this process owns a complete native viewing context.
  func classifyInventory(
    _ observation: IOSVaultInventoryObservation,
    diagnostics: IOSPhraseDiagnosticTrace? = nil
  ) -> Result<IOSVaultInventoryObservation, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard observation.state == .locked else { return .success(observation) }
    diagnostics?.mark("inventory")
    let viewingStatus = sessions.viewingStatus()
    if viewingStatus == 0 {
      viewingBootstrap = .ready
      return .success(observation)
    }
    switch viewingStatus {
    case 14, 15: diagnostics?.fail("viewing-absent")
    case 4: diagnostics?.fail("viewing-pending")
    default: diagnostics?.fail("viewing-internal")
    }
    switch viewingBootstrap {
    case .unattempted: return .failure(.unavailable)
    case .retryRequired(let failure): return .failure(failure)
    case .ready, .invalidated: return .failure(.unavailable)
    }
  }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    inactiveResetAttempted = false
    backgroundCloseAttempted = false
    lifetime.didBecomeActive()
    if let operation, let result = operation.ready {
      deliver(operation, result, passphraseAttempt: operation.passphraseAttempt)
    }
  }

  func willResignActive(allowIdleReset: Bool = true, preserveAdmittedOperation: Bool) {
    precondition(Thread.isMainThread)
    lifetime.willResignActive(
      preserveAdmittedOperation: preserveAdmittedOperation)
    guard !preserveAdmittedOperation else { return }
    if let display = phraseDisplay {
      retirePhraseDisplay(display, failure: .phraseInterrupted)
    }
    cancelAndResetOwner(
      allowIdleReset: allowIdleReset, closeSelectedContext: false)
  }

  func didEnterBackground(allowIdleReset: Bool = true) {
    precondition(Thread.isMainThread)
    lifetime.didEnterBackground()
    if let display = phraseDisplay { retirePhraseDisplay(display, failure: .phraseInterrupted) }
    cancelAndResetOwner(allowIdleReset: allowIdleReset, closeSelectedContext: true)
  }

  private func cancelAndResetOwner(allowIdleReset: Bool, closeSelectedContext: Bool) {
    let resetOwner = !inactiveResetAttempted
    let closeContext = closeSelectedContext && !backgroundCloseAttempted
    guard resetOwner || closeContext else { return }
    inactiveResetAttempted = true
    if closeContext { backgroundCloseAttempted = true }
    let finishInterruption = { [weak self] in
      guard let self else { return }
      // A permission prompt can make the scene inactive without backgrounding
      // it. Retire the request, but keep the selected viewing-only identity.
      guard closeContext else {
        if resetOwner, allowIdleReset, !self.isBusy { _ = self.resetNativeOwner() }
        return
      }
      self.closePassphraseContext { result in
        if case .success(false) = result, resetOwner, allowIdleReset, !self.isBusy {
          _ = self.resetNativeOwner()
        }
      }
    }
    if let operation {
      // A public status read is informational and may itself be unavailable.
      // The native close-begin result is the authority for hidden ownership.
      cleanupWaiters.append { _ in finishInterruption() }
      let failure: IOSVaultFailure
      if case .read(.phrase) = operation.intent { failure = .phraseInterrupted }
      else { failure = .cancelled }
      retire(operation, failure: failure)
    }
    else { finishInterruption() }
  }

  func cancel(completion: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if let completion { cleanupWaiters.append(completion) }
    if let operation { retire(operation, failure: .cancelled) }
    else { notifyCleanupWaiters() }
  }

  @discardableResult
  private func resetNativeOwner() -> Bool {
    precondition(Thread.isMainThread)
    precondition(!isBusy)
    let custody: Custody
    do { custody = try captureCustody() } catch { return false }
    let released = admission.transition { custody.isCurrent && sessions.reset() }
    if !released { latchCleanupFault() }
    custody.close(released: released)
    return released && !hasCleanupFault
  }

  #if DEBUG
  func removeConfirmedVault(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let removal: IOSVaultStorageGate.Removal
    do { removal = try storageGate.reserveRemoval() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let cleared = admission.transition { sessions.reset() }
    guard cleared, let ticket = lifetime.reserve() else {
      if !cleared { lifetime.latchCleanupFault(); removal.block() }
      removal.close()
      completion(.failure(hasCleanupFault ? .storage : .inactive)); return
    }
    lifetime.beginCleanup(ticket)
    worker.async {
      let result: Result<Void, IOSVaultFailure>
      do { result = .success(try removal.commit { try self.store.removeConfirmed().get() }) }
      catch { result = .failure(.storage) }
      DispatchQueue.main.async {
        let released: Bool
        if case .success = result {
          released = self.admission.transition { self.sessions.viewingInvalidate() == 0 && self.sessions.networkWalletRemoved() == 0 }
          self.viewingBootstrap = released ? .unattempted : .invalidated
        } else { released = false }
        self.lifetime.finishCleanup(released: released)
        if !released { removal.block() }
        self.notifyCleanupWaiters()
        completion(self.hasCleanupFault ? .failure(.storage) : result)
        removal.close()
      }
    }
  }

  /// Isolated single-record fixture support for strict native primitive tests.
  /// Product recovery is owned exclusively by IOSMultiWalletRecoveryCommitter.
  @discardableResult
  func completeRestoredDraft(token: VaultNativeToken, deadline: TimeInterval,
                             completion: @escaping Completion) -> Bool {
    commitRestoredDraft(token: token, deadline: deadline, completion: completion)
  }

  private func commitRestoredDraft(token: VaultNativeToken, deadline: TimeInterval,
                                   completion: @escaping Completion) -> Bool {
    precondition(Thread.isMainThread)
    let answers = IOSVaultAnswers.restoredDraft()
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return false }
    guard deadline.isFinite, deadline > now(), deadline - now() <= 300 else {
      completion(.failure(.expired)); return false
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return false }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let accepted: Operation? = admission.transition {
      guard let ticket = lifetime.reserve(deadline: deadline) else { return nil }
      var begun = sessions.viewingInstallBegin()
      defer { withUnsafeMutableBytes(of: &begun.install) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begun.install) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else { lifetime.cancel(ticket); return nil }
      let viewing = IOSViewingInstallOwner(&begun.install, cancel: sessions.viewingInstallCancel)
      let operation = Operation(ticket: ticket, intent: .create(token, answers, viewing), custody: custody,
                                completion: displayCompletion(completion))
      start(operation)
      return operation
    }
    guard let operation = accepted else { answers.erase(); completion(.failure(.inactive)); return false }
    retained = true
    let ticket = operation.ticket
    worker.async {
      let buffer = self.lifetime.isCurrent(ticket) && custody.isCurrent ? answers.confirm(token) : nil
      #if DEBUG
      self.beforeCreateCommit?()
      #endif
      DispatchQueue.main.async {
        guard self.operation === operation else { return }
        guard let buffer else {
          self.retire(operation, failure: self.lifetime.currentFailure(ticket) ?? .cancelled)
          return
        }
        let result = self.lifetime.commitIfActive(ticket) { () -> Result<IOSVaultReadResult, IOSVaultFailure> in
          guard custody.isCurrent else { return .failure(.cancelled) }
          self.creationReconciled = false
          guard case .create(_, _, let viewing) = operation.intent else { return .failure(.storage) }
          let committed = self.store.addConfirmed(buffer, viewing: viewing)
          buffer.close()
          if case .success = committed { self.creationReconciled = true }
          return committed
        }
          ?? .failure(self.lifetime.currentFailure(ticket) ?? .cancelled)
        self.deliver(operation, result)
      }
    }
    return true
  }
  #endif

  func reviewSigningRound(token: VaultNativeToken, deadline: TimeInterval,
                          completion: @escaping SigningRoundReviewCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    guard deadline.isFinite, deadline > now(), deadline - now() <= 300 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let accepted = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return false }
      let handle = IOSNativeHandle(token)
      let operation = Operation(ticket: ticket, intent: .read(.signingRoundReview(handle)),
                                custody: custody) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.signingRoundReview(let review, let lifetime)):
          completion(.success((review, lifetime)))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      start(operation)
      worker.async {
        let result = handle.withValue { token in
          self.store.reviewSigningRound(
            token: token, admission: self.admission, admissionTicket: admissionTicket,
            isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent })
        } ?? .failure(.cancelled)
        DispatchQueue.main.async {
          guard self.operation === operation else { (try? result.get())?.closePresentation(); return }
          operation.ready = result
          self.deliver(operation, result)
        }
      }
      retained = true
      return true
    }
    if !accepted { completion(.failure(.inactive)) }
  }

  /// Validate the returned approval lease before credential admission and the
  /// one and only protected read, all on main.
  func finishSigningRound(review: VaultNativeToken, binding: [UInt8], pinDisplayDetail: [String: Any]?,
                          deadline _: TimeInterval,
                          admitted: () -> Void,
                          diagnostics: IOSPhraseDiagnosticTrace,
                          completion: @escaping SigningRoundFinishCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure {
      diagnostics.mark("signing-admission")
      diagnostics.fail(failure.diagnosticReason)
      completion(.failure(failure)); return
    }
    guard binding.count == 32 else {
      diagnostics.mark("signing-admission")
      diagnostics.fail("invalid-input")
      completion(.failure(.invalidInput)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch {
      let failure = (error as? IOSVaultFailure) ?? .storage
      diagnostics.mark("signing-admission")
      diagnostics.fail(failure.diagnosticReason)
      completion(.failure(failure)); return
    }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    var approvalLeaseExpired = false
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      diagnostics.mark("signing-round-approve")
      var begun = binding.withUnsafeBufferPointer { sessions.approveRound(review, $0) }
      defer { withUnsafeMutableBytes(of: &begun.lease) { IOSSharedSpendBytes.erase($0) } }
      let nonzero = withUnsafeBytes(of: begun.lease) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else {
        if begun.status != 0, nonzero {
          diagnostics.fail("storage", nativeStatus: begun.status)
          latchCleanupFault(custody); return .storage
        }
        let mapped: IOSVaultFailure
        switch begun.status {
        case 4: mapped = .busy
        case 5: mapped = .expired
        case 7, 14, 15: mapped = .unavailable
        case 9: latchCleanupFault(custody); mapped = .storage
        case 13: mapped = .resourceLimit
        case 21: mapped = .oneTimeAddressVerificationDisabled
        default: mapped = IOSVaultFailure.ownerFailure(begun.status) ?? .native
        }
        diagnostics.fail(mapped.diagnosticReason, nativeStatus: begun.status)
        return mapped
      }
      diagnostics.mark("signing-lifetime")
      guard let qrLifetime = IOSQrLifetime.capture(
              kind: begun.lifetime_kind, remainingMs: begun.remaining_ms, now: now()) else {
        diagnostics.fail("storage", nativeStatus: 0)
        latchCleanupFault(custody); return .storage
      }
      guard let actionDeadline = qrLifetime.protectedActionDeadline(now: now()) else {
        diagnostics.fail("expired", nativeStatus: 0)
        approvalLeaseExpired = true
        return .expired
      }
      guard let ticket = lifetime.reserve(deadline: actionDeadline) else {
        // The terminal owner retained by IOSSigningRoundCoordinator performs
        // exact cleanup; this lease is never exposed or reused here.
        diagnostics.mark("signing-lifetime")
        diagnostics.fail("inactive", nativeStatus: 0)
        return .inactive
      }
      admitted()
      let owner = IOSSigningRoundLeaseOwner(taking: &begun.lease, pinDisplayDetail: pinDisplayDetail)
      read(ticket: ticket, intent: .signingRoundFinish(owner), custody: custody,
           admissionTicket: admissionTicket,
           diagnostics: diagnostics) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.signingRoundResponse(let response, let lifetime)):
          defer { response.close() }
          completion(.success((response.value, lifetime)))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure {
      diagnostics.fail(failure.diagnosticReason)
      completion(approvalLeaseExpired ? .approvalLeaseExpired : .failure(failure))
    }
  }

  /// Acquires the original counted use before enqueueing on the existing
  /// custody queue. Disposal and the originating Main callback precede release.
  func signingRoundFrame(response: VaultRoundResponseHandle, index: Int,
                         metadata: IOSSigningRoundMetadata.Identity, originalLifetime: IOSQrLifetime,
                         fence: IOSSigningRoundFrameFence,
                         diagnostics: IOSPhraseDiagnosticTrace,
                         completion: @escaping (Result<(IOSSharedSpendFrame, IOSQrLifetime), IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    diagnostics.mark("signing-response-frame-0")
    guard fence.isCurrent, metadata.countForSlot(index) != nil,
      originalLifetime.failure(now: now()) == nil else {
      diagnostics.fail("cancelled")
      completion(.failure(.cancelled)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let ticket = admission.ticket()
    let handle = IOSNativeHandle(response)
    worker.async {
      defer { handle.close() }
      let parsed: Result<(IOSSharedSpendFrame, IOSQrLifetime), IOSVaultFailure>
      if custody.isCurrent, fence.isCurrent, self.admission.isCurrent(ticket),
        originalLifetime.failure(now: self.now()) == nil {
        diagnostics.mark("signing-response-frame-0")
        let buffer = IOSSigningRoundFrameBuffer(self.sessions.responseFrameRound(handle.value, UInt32(index)))
        parsed = buffer.copy(index: index, metadata: metadata, lifetime: originalLifetime, now: self.now())
        if case .failure(let failure) = parsed {
          diagnostics.fail(failure.diagnosticReason, nativeStatus: buffer.nativeStatus)
        }
        buffer.close()
      } else {
        diagnostics.mark("signing-admission")
        diagnostics.fail("cancelled")
        parsed = .failure(.cancelled)
      }
      DispatchQueue.main.async {
        defer { custody.close(released: !self.hasCleanupFault) }
        guard custody.isCurrent, fence.isCurrent, self.admission.isCurrent(ticket),
          originalLifetime.failure(now: self.now()) == nil else {
          if case .success(let (frame, _)) = parsed { frame.close() }
          completion(.failure(.cancelled)); return
        }
        completion(parsed)
      }
    }
  }

  func redisplaySigningRound(response: VaultRoundResponseHandle, deadline: TimeInterval,
                             diagnostics: IOSPhraseDiagnosticTrace,
                             completion: @escaping SigningRoundRedisplayCompletion) {
    precondition(Thread.isMainThread)
    diagnostics.mark("signing-round-redisplay")
    guard deadline.isFinite, deadline > now(), deadline - now() <= 300 else {
      diagnostics.fail("expired")
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch {
      let failure = (error as? IOSVaultFailure) ?? .storage
      diagnostics.fail(failure.diagnosticReason)
      completion(.failure(failure)); return
    }
    let ticket = admission.ticket()
    let handle = IOSNativeHandle(response)
    worker.async {
      defer { handle.close() }
      guard custody.isCurrent, self.now() < deadline, self.admission.isCurrent(ticket) else {
        diagnostics.fail("cancelled")
        DispatchQueue.main.async { custody.close(released: !self.hasCleanupFault); completion(.failure(.cancelled)) }
        return
      }
      let native = self.sessions.redisplayRound(handle.value)
      diagnostics.mark("signing-round-redisplay")
      let buffer = IOSNativeVaultBuffer(native)
      let parsed: Result<(IOSSigningRoundMetadata, IOSQrLifetime), IOSVaultFailure>
      if native.status == 0,
         let qrLifetime = IOSQrLifetime.capture(
           kind: native.lifetime_kind, remainingMs: native.remaining_ms, now: self.now()),
         let frames = buffer.withBytes({ IOSSigningRoundMetadata(bytes: $0) }) ?? nil {
        parsed = .success((frames, qrLifetime))
      } else if native.status != 0 && (!buffer.isEmptyAllocation || native.lifetime_kind != 0 || native.remaining_ms != 0) {
        diagnostics.fail("native", nativeStatus: native.status)
        parsed = .failure(.native)
      } else {
        let failure: IOSVaultFailure
        switch native.status {
        case 5: failure = .expired
        case 11: failure = .networkMismatch
        case 9: self.latchCleanupFault(); failure = .storage
        case 13: failure = .resourceLimit
        case 20: failure = .consensusBranchExpiry
        case 21: failure = .oneTimeAddressVerificationDisabled
        case 22: failure = .unsupportedRequest
        case 23: failure = .unsupportedVersion
        default: failure = IOSVaultFailure.ownerFailure(native.status) ?? .native
        }
        diagnostics.fail(failure.diagnosticReason, nativeStatus: native.status)
        parsed = .failure(failure)
      }
      buffer.close()
      DispatchQueue.main.async {
        defer { custody.close(released: !self.hasCleanupFault) }
        if case .failure(.storage) = parsed { completion(parsed); return }
        guard custody.isCurrent, self.admission.isCurrent(ticket), self.now() < deadline else {
          if case .success(let value) = parsed { value.0.close() }
          completion(.failure(.cancelled)); return
        }
        completion(parsed)
      }
    }
  }

  func exportAccount(id: String, kind: IOSAccountExportKind = .account, completion: @escaping AccountExportCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    guard var intent = IOSAccountReveal.intentBytes(id) else { completion(.failure(.native)); return }
    defer { intent.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      var begin = intent.withUnsafeBufferPointer {
        sessions.beginAccountExport(kind, $0)
      }
      defer { withUnsafeMutableBytes(of: &begin.lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.lease) { $0.contains { $0 != 0 } }
      guard begin.status == 0, nonzero else {
        if nonzero {
          _ = sessions.cancelAccountExport(begin.lease)
          latchCleanupFault(custody)
          return .storage
        }
        guard [UInt32(4), 7, 14, 15].contains(begin.status) else {
          latchCleanupFault(custody)
          return .storage
        }
        switch begin.status {
        case 4: return .busy
        case 7, 14, 15: return .unavailable
        default: return .storage
        }
      }
      guard let qrLifetime = IOSQrLifetime.capture(
        kind: begin.lifetime_kind, remainingMs: begin.remaining_ms, now: now()),
        let actionDeadline = qrLifetime.protectedActionDeadline(now: now()),
        let ticket = lifetime.reserve(deadline: actionDeadline)
      else {
        _ = sessions.cancelAccountExport(begin.lease)
        return .expired
      }
      let owner = IOSAccountExportOwner(
        id: id, kind: kind, deadline: actionDeadline, token: &begin.lease,
        cancel: sessions.cancelAccountExport
      )
      discloseAccount(ticket: ticket, owner: owner, custody: custody,
        admissionTicket: admissionTicket) { result in
          switch result {
          case .failure(let failure): completion(.failure(failure))
          case .success(.display(let buffer)): completion(.success((buffer, qrLifetime)))
          case .success:
            self.latchCleanupFault(custody)
            completion(.failure(.storage))
          }
        }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  /// The Quantum-Safe receive address is derived from the seed, so each reveal
  /// is one fresh protected read with purpose 5 under the signing credential
  /// policy. Like the account QR, the display is untimed. Nothing is stored.
  func revealQuantumSafeAddress(id: String, completion: @escaping AccountExportCompletion) {
    revealFromSeed(id: id, intent: { .pqReceiveAddress(IOSNativeHandle($0)) }, completion: completion)
  }

  /// The account QR with Quantum storage keys: the same account export as
  /// `exportAccount(kind: .account)`, plus public keys only the seed can derive,
  /// so each reveal is one fresh protected read with purpose 6 under the same
  /// credential policy. The display is untimed. Nothing is stored.
  func revealQuantumSafeAccount(id: String, completion: @escaping AccountExportCompletion) {
    revealFromSeed(id: id, intent: { .pqAccountQr(IOSNativeHandle($0)) }, completion: completion)
  }

  private func revealFromSeed(
    id: String, intent makeIntent: (VaultNativeToken) -> IOSVaultReadIntent,
    completion: @escaping AccountExportCompletion
  ) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    guard let intent = IOSAccountReveal.intentBytes(id), intent.contains(where: { $0 != 0 }) else {
      completion(.failure(.native)); return
    }
    var token = VaultNativeToken()
    defer { withUnsafeMutableBytes(of: &token) { IOSSharedSpendBytes.erase($0) } }
    withUnsafeMutableBytes(of: &token) { $0.copyBytes(from: intent) }
    guard let qrLifetime = IOSQrLifetime.capture(kind: IOSQrLifetime.untimedTag, remainingMs: 0, now: now()),
          let actionDeadline = qrLifetime.protectedActionDeadline(now: now()) else {
      completion(.failure(.native)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: actionDeadline) else { return .inactive }
      read(ticket: ticket, intent: makeIntent(token), custody: custody,
           admissionTicket: admissionTicket) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.display(let buffer)): completion(.success((buffer, qrLifetime)))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  private func discloseAccount(
    ticket: IOSVaultLifetime.Ticket, owner: IOSAccountExportOwner, custody: Custody,
    admissionTicket: IOSRustAdmission.Ticket, completion: @escaping NativeCompletion
  ) {
    let operation = Operation(ticket: ticket, intent: .exportAccount(owner),
      custody: custody, completion: completion)
    start(operation)
    let dispatchExport: () -> Void = {
      self.worker.async {
        let result: Result<IOSVaultReadResult, IOSVaultFailure> = {
          guard self.lifetime.isCurrent(ticket), custody.isCurrent,
                self.admission.isCurrent(admissionTicket), self.now() < owner.deadline
          else { return .failure(.cancelled) }
          guard let finished = owner.finish({ self.sessions.finishAccountExport($0) })
          else { return .failure(.cancelled) }
          let pairing = IOSNativeVaultBuffer(finished.result)
          guard finished.publish else { return .failure(.cancelled) }
          guard pairing.status == 0 else { return pairing.publicResult() }
          if owner.kind == .receiveAddress {
            guard self.lifetime.isCurrent(ticket), custody.isCurrent,
                  self.admission.isCurrent(admissionTicket), self.now() < owner.deadline
            else { return .failure(.cancelled) }
            return pairing.publicResult(maximumBytes: 96 * 1024)
          }
          defer { pairing.close() }
          return pairing.withBytes { bytes in
            guard self.lifetime.isCurrent(ticket), custody.isCurrent,
                  self.admission.isCurrent(admissionTicket), self.now() < owner.deadline
            else { return .failure(.cancelled) }
            let display = IOSNativeVaultBuffer(self.sessions.renderAccount(bytes))
            guard self.lifetime.isCurrent(ticket), custody.isCurrent,
                  self.admission.isCurrent(admissionTicket), self.now() < owner.deadline
            else { display.close(); return .failure(.cancelled) }
            return display.publicResult(maximumBytes: 96 * 1024)
          } ?? .failure(.native)
        }()
        DispatchQueue.main.async {
          guard self.operation === operation else {
            (try? result.get())?.closePresentation(); return
          }
          operation.ready = result
          self.deliver(operation, result)
        }
      }
    }
    guard owner.kind == .account else { dispatchExport(); return }

    operation.accountAuthorizationPending = true
    let completed: (Result<Void, IOSVaultFailure>) -> Void = { result in
      // Admission still owns its transition lock when a synchronous handler
      // returns. Retire the single export owner only after leaving that lock.
      DispatchQueue.main.async {
        guard self.operation === operation, operation.accountAuthorizationPending else { return }
        operation.accountAuthorizationPending = false
        var authorizationFailure: IOSVaultFailure?
        if case .failure(let failure) = result {
          authorizationFailure = failure.custodyReadFailure
          if failure == .storage { self.latchCleanupFault(custody) }
        }
        if let deferred = operation.deferredRetirement {
          operation.deferredRetirement = nil
          let failure = authorizationFailure?.isBiometricPolicyChange == true && deferred.failure != .storage
            ? authorizationFailure : (deferred.failure ?? .cancelled)
          let invalidate = authorizationFailure.map {
            self.protectedCustodyFault(operation.intent, $0)
          } ?? false
          self.retire(operation, failure: failure,
            invalidateViewing: deferred.invalidateViewing || invalidate)
          return
        }
        guard self.lifetime.isCurrent(ticket), custody.isCurrent,
              self.admission.isCurrent(admissionTicket), owner.permitsAuthorization,
              self.now() < owner.deadline else {
          self.retire(operation, failure: .cancelled)
          return
        }
        switch result {
        case .success: dispatchExport()
        case .failure(let failure):
          let failed: Result<IOSVaultReadResult, IOSVaultFailure> = .failure(failure.custodyReadFailure)
          operation.ready = failed
          self.deliver(operation, failed)
        }
      }
    }
    guard let lease = owner.authorizationLease(), lease.count == 32,
          lease.contains(where: { $0 != 0 }), let selectedVerification else {
      completed(.failure(.unavailable))
      return
    }
    let request = IOSSelectedWalletVerificationRequest(
      lease: lease, deadline: min(owner.deadline, ticket.deadline ?? owner.deadline),
      isCurrent: { [lifetime = self.lifetime, admission = self.admission] in
        lifetime.isCurrent(ticket) && custody.isCurrent &&
          admission.isCurrent(admissionTicket) && owner.permitsAuthorization
      })
    // The handler may inspect its exact admission ticket before showing UI.
    // Leave the current transition's nonrecursive mutex before invoking it.
    DispatchQueue.main.async {
      guard self.operation === operation, operation.accountAuthorizationPending,
            request.isCurrent() else {
        completed(.failure(.cancelled))
        return
      }
      selectedVerification(request, completed)
    }
  }

  /// Reserves the sole pending native context before the modal accepts input.
  /// The completion is terminal for this id; attempt-level credential failures
  /// are returned by `submitPassphrase`/`retryPassphraseAuthentication`.
  func beginPassphrase(
    id: String,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> IOSVaultFailure? {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { return failure }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { return (error as? IOSVaultFailure) ?? .storage }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { _ in
      guard let ticket = lifetime.reserve() else { return .inactive }
      var begun = sessions.beginPassphraseContext()
      defer { withUnsafeMutableBytes(of: &begun.context) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begun.context) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else {
        lifetime.cancel(ticket)
        if nonzero {
          _ = sessions.cancelPassphraseContext(begun.context)
          latchCleanupFault(custody)
          return .storage
        }
        switch begun.status {
        case 4: return .busy
        case 5: return .expired
        case 7, 14, 15: return .unavailable
        default: return .native
        }
      }
      let owner = IOSPassphraseContextOwner(
        id: id, token: &begun.context,
        cancel: sessions.cancelPassphraseContext)
      let operation = Operation(
        ticket: ticket, intent: .read(.passphrase(owner)), custody: custody
      ) { result in
        switch result {
        case .success(.passphraseOpened): completion(.success(()))
        case .failure(let failure): completion(.failure(failure))
        case .success: completion(.failure(.storage))
        }
      }
      start(operation)
      retained = true
      return nil
    }
    return failure
  }

  func submitPassphrase(
    id: String, first: IOSPassphraseUTF8, confirmation: IOSPassphraseUTF8,
    submitted: (() -> Void)? = nil,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let operation, case .read(.passphrase(let owner)) = operation.intent,
          owner.id == id, operation.passphraseAttempt == nil else {
      completion(.failure(.cancelled)); return
    }
    guard lifetime.currentFailure(operation.ticket) == nil else {
      retire(operation, failure: .cancelled); return
    }
    let attempt = beginPassphraseAttempt(operation, completion: completion)
    var status: UInt32?
    admission.transition {
      _ = first.withBytes { firstBytes in
        _ = confirmation.withBytes { confirmationBytes in
          status = owner.submit(first: firstBytes, confirmation: confirmationBytes) {
            sessions.submitPassphraseContext($0, $1, $2)
          }
        }
      }
    }
    switch status {
    case 0?:
      submitted?()
      startPassphraseAuthentication(operation, attempt: attempt)
    case 5?: retire(operation, failure: .expired)
    case 13?: finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.resourceLimit))
    case 16?: finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.passphraseMismatch))
    case 1?: finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.invalidInput))
    case nil: finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.cancelled))
    default:
      retire(operation, failure: .native)
    }
  }

  func retryPassphraseAuthentication(
    id: String, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let operation, case .read(.passphrase(let owner)) = operation.intent,
          owner.id == id, owner.canRetryAuthentication,
          operation.passphraseAttempt == nil else {
      completion(.failure(.cancelled)); return
    }
    guard lifetime.currentFailure(operation.ticket) == nil else {
      retire(operation, failure: .cancelled); return
    }
    let attempt = beginPassphraseAttempt(operation, completion: completion)
    startPassphraseAuthentication(operation, attempt: attempt)
  }

  private func beginPassphraseAttempt(
    _ operation: Operation, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> PassphraseAttempt {
    let attempt = PassphraseAttempt(deadline: now() + Self.passphraseActionBudget, completion: completion)
    operation.passphraseAttempt = attempt
    let timer = DispatchWorkItem { [weak self, weak operation, weak attempt] in
      guard let self, let operation, let attempt, self.operation === operation,
            operation.passphraseAttempt === attempt else { return }
      attempt.cancel()
      self.retire(operation, failure: .expired)
    }
    attempt.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.passphraseActionBudget, execute: timer)
    return attempt
  }

  private func finishPassphraseAttempt(
    _ operation: Operation, attempt: PassphraseAttempt,
    result: Result<Void, IOSVaultFailure>
  ) {
    guard self.operation === operation, operation.passphraseAttempt === attempt else { return }
    attempt.cancel()
    operation.passphraseAttempt = nil
    let callback = attempt.completion
    attempt.completion = nil
    callback?(result)
  }

  private func startPassphraseAuthentication(
    _ operation: Operation, attempt: PassphraseAttempt
  ) {
    guard case .read(.passphrase(let owner)) = operation.intent,
          operation.passphraseAttempt === attempt else {
      finishPassphraseAttempt(operation, attempt: attempt, result: .failure(.busy)); return
    }
    let admissionTicket = admission.ticket()
    worker.async {
      let result = self.store.useProtected(
        intent: .passphrase(owner), admission: self.admission,
        admissionTicket: admissionTicket,
        isCurrent: {
          attempt.isCurrent(now: self.now) && self.lifetime.isCurrent(operation.ticket) && operation.custody.isCurrent
        },
        now: self.now)
      let delivery = {
        guard self.operation === operation, operation.passphraseAttempt === attempt else {
          (try? result.get())?.closePresentation(); return
        }
        guard attempt.isCurrent(now: self.now) else {
          (try? result.get())?.closePresentation()
          self.retire(operation, failure: .expired)
          return
        }
        operation.ready = result
        self.deliver(operation, result, passphraseAttempt: attempt)
      }
      DispatchQueue.main.async {
        #if DEBUG
        self.capturePassphraseAttemptDelivery?(delivery)
        #endif
        delivery()
      }
    }
  }

  func cancelPassphrase(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let operation, case .read(.passphrase(let owner)) = operation.intent, owner.id == id else {
      if retiringPassphraseId == id { cleanupWaiters.append { completion($0.map { true }) } }
      else { completion(hasCleanupFault ? .failure(.storage) : .success(false)) }
      return
    }
    cleanupWaiters.append { completion($0.map { true }) }
    retire(operation, failure: .cancelled)
  }

  func walletContext() -> IOSWalletContext? {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { return nil }
    let ticket = admission.ticket()
    guard var state = admission.dispatch(ticket, { sessions.passphraseContextStatus() }) else { return nil }
    defer { withUnsafeMutableBytes(of: &state) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard state.status == 0, state.generation != 0 else { return nil }
    switch state.kind {
    case 1:
      return IOSWalletContext(kind: .base, generation: state.generation)
    case 2:
      return IOSWalletContext(kind: .passphrase, generation: state.generation)
    default: return nil
    }
  }

  func passphraseContextKind() -> IOSPassphraseContextKind { walletContext()?.kind ?? .unavailable }

  func closePassphraseContext(completion: ((Result<Bool, IOSVaultFailure>) -> Void)?) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { completion?(.failure(.storage)); return }
    if let operation, case .read(.passphrase) = operation.intent {
      cleanupWaiters.append { completion?($0.map { true }) }
      retire(operation, failure: .cancelled)
      return
    }
    guard operation == nil else { completion?(.failure(.busy)); return }
    let transitions = sessionTransitions
    let begun = admission.transition { transitions.call(.closeRequest) }
    guard begun.status == 0, begun.ticket != 0 else {
      _ = transitions.call(.cleanupFailed, ticket: begun.ticket)
      latchCleanupFault()
      completion?(.failure(.storage))
      return
    }
    retainCloseCallback()
    worker.async {
      var result = transitions.call(.closeStep, ticket: begun.ticket)
      while result.status == 4 {
        Thread.sleep(forTimeInterval: 0.01)
        result = transitions.call(.closeStep, ticket: begun.ticket)
      }
      let terminal = result
      DispatchQueue.main.async {
        self.releaseCloseCallback()
        // Re-read the exact terminal receipt after the queue hop. A successor
        // selection must never receive this retired caller's completion.
        let current = terminal.status == 0
          ? transitions.call(.closeStep, ticket: begun.ticket) : terminal
        switch current.status {
        case 0: completion?(.success(current.changed != 0))
        case 15: completion?(.failure(.cancelled))
        default:
          _ = transitions.call(.cleanupFailed, ticket: begun.ticket)
          self.latchCleanupFault()
          completion?(.failure(.storage))
        }
        self.notifyCleanupWaiters()
      }
    }
  }

  func revealPhrase(id: String, conceal: @escaping (IOSVaultFailure) -> Void,
                    diagnostics: IOSPhraseDiagnosticTrace? = nil,
                    readAuthorized: @escaping () -> Void,
                    completion: @escaping PhraseCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure {
      diagnostics?.fail(failure.diagnosticReason); completion(.failure(failure)); return
    }
    let deadline = now() + 120
    let custody: Custody
    do { custody = try captureCustody() }
    catch {
      let failure = (error as? IOSVaultFailure) ?? .storage
      diagnostics?.fail(failure.diagnosticReason); completion(.failure(failure)); return
    }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else {
        diagnostics?.fail(IOSVaultFailure.inactive.diagnosticReason); return .inactive
      }
      var begin = sessions.beginPhrase()
      defer { withUnsafeMutableBytes(of: &begin) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.handle) { $0.contains(where: { $0 != 0 }) }
      guard begin.status == 0, nonzero else {
        lifetime.cancel(ticket)
        // Only documented keyless rejection is safe to classify as not admitted.
        // An ambiguous result never permits a global reset of another owner.
        guard !nonzero, [UInt32(4), 7].contains(begin.status) else {
          diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
          latchCleanupFault(custody); return .storage
        }
        let failure: IOSVaultFailure = begin.status == 4 ? .busy : .unavailable
        diagnostics?.fail(failure.diagnosticReason)
        return failure
      }
      let owner = IOSPhraseOwner(id: id, deadline: deadline, handle: &begin.handle, conceal: conceal)
      read(ticket: ticket, intent: .phrase(owner), custody: custody, admissionTicket: admissionTicket,
           diagnostics: diagnostics, phraseReadAuthorized: readAuthorized) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.phrase(let words)): completion(.success(words))
        case .success:
          diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure {
      diagnostics?.fail(failure.diagnosticReason)
      completion(.failure(failure))
    }
  }

  /// Releases only the already authenticated, exact one-use phrase read.
  /// The original lifetime, custody and grant are rechecked by the worker.
  func consumePhrase(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let operation, case .read(.phrase(let owner)) = operation.intent,
          owner.id == id, operation.custody.isCurrent,
          lifetime.isCurrent(operation.ticket), let read = operation.phraseRead else { return false }
    operation.phraseRead = nil
    operation.cancelPhraseRead = nil
    read()
    return true
  }

  func closePhrase(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let display = phraseDisplay, display.owner.id == id {
      cleanupWaiters.append { completion($0.map { true }) }
      retirePhraseDisplay(display, failure: nil)
    } else if let operation, case .read(.phrase(let owner)) = operation.intent, owner.id == id {
      cleanupWaiters.append { completion($0.map { true }) }
      retire(operation, failure: .cancelled)
    } else if retiringPhraseId == id {
      cleanupWaiters.append { completion($0.map { true }) }
    } else { completion(hasCleanupFault ? .failure(.storage) : .success(false)) }
  }

  private func retirePhraseDisplay(_ display: PhraseDisplay, failure: IOSVaultFailure?) {
    guard phraseDisplay === display else { return }
    lifetime.beginCleanup(display.ticket)
    phraseDisplay = nil
    retiringPhraseId = display.owner.id
    if let failure { display.owner.conceal(failure) }
    display.words.close()
    worker.async {
      let released = display.owner.withHandle {
        [UInt32(0), 2, 5].contains(self.sessions.cancelHandle($0))
      } ?? false
      display.owner.close()
      DispatchQueue.main.async {
        self.lifetime.finishCleanup(released: released)
        display.custody.close(released: released && !self.hasCleanupFault)
        if self.retiringPhraseId == display.owner.id { self.retiringPhraseId = nil }
        self.notifyCleanupWaiters()
      }
    }
  }

  func verifyAddress(handle: VaultNativeToken, candidate: IOSAddressBytes, network: IOSVaultNetwork,
                     deadline: TimeInterval, completion: @escaping AddressCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    guard deadline.isFinite, deadline > now(), deadline - now() <= 120 else { completion(.failure(.expired)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    guard withUnsafeBytes(of: handle, { $0.contains(where: { $0 != 0 }) }),
          let input = candidate.withBytes({ bytes -> IOSAddressVerificationInput? in
            guard (1...512).contains(bytes.count),
                  let classified = IOSAddressClassification.classify(bytes),
                  classified.status == 0, classified.category == 1 else { return nil }
            return IOSAddressVerificationInput(handle, bytes, expectedNetwork: network.rawValue)
          }) ?? nil else { completion(.failure(.native)); return }
    let accepted = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return false }
      let operation = Operation(ticket: ticket, intent: .read(.addressVerify(input)), custody: custody) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.address(let verified)): completion(.success(verified))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      start(operation)
      worker.async {
        let result = self.store.verifyAddress(
          input: input, admission: self.admission, admissionTicket: admissionTicket,
          isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent })
        #if DEBUG
        self.beforeAddressDelivery?()
        #endif
        DispatchQueue.main.async {
          guard self.operation === operation else { (try? result.get())?.closePresentation(); return }
          operation.ready = result
          self.deliver(operation, result)
        }
      }
      retained = true
      return true
    }
    if !accepted { input.close(); completion(.failure(.inactive)) }
  }

  func discardResponse(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let operation, operation.delivered, operation.response != nil else {
      completion(.failure(.cancelled)); return
    }
    cleanupWaiters.append(completion)
    retire(operation, failure: nil)
  }

  private func read(ticket: IOSVaultLifetime.Ticket, intent: IOSVaultReadIntent, custody: Custody,
                    admissionTicket: IOSRustAdmission.Ticket,
                    diagnostics: IOSPhraseDiagnosticTrace? = nil,
                    protectedStore: IOSVaultStore? = nil,
                    phraseReadAuthorized: (() -> Void)? = nil,
                    completion: @escaping NativeCompletion) {
    let operation = Operation(
      ticket: ticket, intent: .read(intent), custody: custody,
      diagnostics: diagnostics, completion: completion)
    start(operation)
    let capturedStore = protectedStore ?? store
    let dispatchRead: (Data, Data) -> Void = { authorizationIntent, authorizationGrant in
      if !authorizationGrant.isEmpty {
        operation.selectedGrantCleanupPending = true
      }
      self.worker.async {
        let result = capturedStore.useProtected(intent: intent,
          admission: self.admission, admissionTicket: admissionTicket,
          isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent },
          now: self.now,
          diagnostics: diagnostics, authorizationIntent: authorizationIntent,
          authorizationGrant: authorizationGrant)
        let grantReleased = authorizationGrant.isEmpty || self.releaseSelectedGrant(
          authorizationGrant, allowConsumed: true)
        #if DEBUG
        if case .addressVerify = intent { self.beforeAddressDelivery?() }
        #endif
        DispatchQueue.main.async {
          self.finishSelectedRead(
            operation, result: result, grantReleased: grantReleased)
        }
      }
    }
    guard let request = selectedReauthorizationRequest(for: intent, deadline: ticket.deadline) else {
      dispatchRead(Data(), Data())
      return
    }
    guard request.intent.count == 33, let selectedReauthorization else {
      // read() is entered while the admission transition still owns its mutex.
      // Retiring synchronously would re-enter admission and deadlock.
      DispatchQueue.main.async { [self, weak operation] in
        guard let operation, self.operation === operation else { return }
        completeSelectedReauthorization(
          operation, intent: intent, result: .failure(.unavailable))
      }
      return
    }
    selectedReauthorization(request) { [self, weak operation] result in
      // A handler may complete synchronously. Leave the admission transition
      // before delivery can retire the operation and enter admission again.
      DispatchQueue.main.async {
        guard let operation else {
          self.drainDetachedSelectedGrant(result)
          return
        }
        guard self.operation === operation else {
          self.drainDetachedSelectedGrant(result)
          return
        }
        guard self.lifetime.isCurrent(ticket), custody.isCurrent else {
          self.finishTerminalSelectedReauthorization(
            operation, result: result)
          return
        }
        switch result {
        case .success(let grant):
          guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
            self.completeSelectedReauthorization(
              operation, intent: intent, result: .failure(.storage))
            return
          }
          if case .phrase = intent {
            guard let phraseReadAuthorized else {
              self.finishTerminalSelectedReauthorization(operation, result: .success(grant)); return
            }
            // Keep the unconsumed grant under this operation's cancellation
            // and original deadline, without blocking the serial worker.
            operation.phraseRead = { dispatchRead(request.intent, grant) }
            operation.cancelPhraseRead = { [weak self, weak operation] in
              guard let self, let operation else { return }
              self.finishTerminalSelectedReauthorization(operation, result: .success(grant))
            }
            phraseReadAuthorized()
          } else { dispatchRead(request.intent, grant) }
        case .failure(let failure):
          // Selected reauthorization authenticates the same fixed Root64 and
          // wallet document as useProtected. Preserve its custody taxonomy so
          // corrupt or missing storage invalidates the process viewing state.
          let deliveredFailure = failure == .cancelled ? failure : failure.custodyReadFailure
          self.completeSelectedReauthorization(
            operation, intent: intent, result: .failure(deliveredFailure))
        }
      }
    }
  }

  /// C5 consumes a successful selected grant. A stale release after C5 is
  /// therefore exact proof that no pending grant remains; before C5, stale is
  /// an unverified cleanup and must fail closed.
  private func releaseSelectedGrant(_ grant: Data, allowConsumed: Bool) -> Bool {
    guard grant.count == 32, grant.contains(where: { $0 != 0 }) else { return false }
    do {
      try store.multiWallet.releasePending(grant)
      return true
    } catch IOSVaultFailure.cancelled {
      return allowConsumed
    } catch {
      return false
    }
  }

  /// A callback for an operation already retired can only drain its exact
  /// grant. It never completes or retires a replacement operation.
  private func drainDetachedSelectedGrant(
    _ result: Result<Data, IOSVaultFailure>
  ) {
    guard case .success(let grant) = result else { return }
    worker.async {
      let released = self.releaseSelectedGrant(grant, allowConsumed: false)
      DispatchQueue.main.async {
        if !released { self.latchCleanupFault() }
      }
    }
  }

  /// Expiry, lifecycle cancellation, or stale custody after C2 still owns an
  /// admitted native lease. Drain the unconsumed grant first, then retire the
  /// exact operation and reply only after its native cleanup completes.
  private func finishTerminalSelectedReauthorization(
    _ operation: Operation,
    result: Result<Data, IOSVaultFailure>
  ) {
    switch result {
    case .failure(let failure):
      if failure == .storage { latchCleanupFault(operation.custody) }
      retire(operation, failure: failure.isBiometricPolicyChange ? failure :
        (lifetime.currentFailure(operation.ticket) ?? .cancelled))
    case .success(let grant):
      guard grant.count == 32, grant.contains(where: { $0 != 0 }) else {
        latchCleanupFault(operation.custody)
        retire(operation, failure: .storage)
        return
      }
      operation.selectedGrantCleanupPending = true
      operation.timer?.cancel()
      worker.async {
        let released = self.releaseSelectedGrant(grant, allowConsumed: false)
        DispatchQueue.main.async {
          operation.selectedGrantCleanupPending = false
            guard self.operation === operation else {
            if !released { self.latchCleanupFault() }
            return
          }
          if !released { self.latchCleanupFault(operation.custody) }
          let deferred = operation.deferredRetirement
          operation.deferredRetirement = nil
          self.retire(
            operation,
            failure: released
              ? (deferred?.failure ?? self.lifetime.currentFailure(operation.ticket) ?? .cancelled)
              : .storage,
            invalidateViewing: deferred?.invalidateViewing ?? false)
        }
      }
    }
  }

  private func finishSelectedRead(
    _ operation: Operation,
    result: Result<IOSVaultReadResult, IOSVaultFailure>,
    grantReleased: Bool
  ) {
    operation.selectedGrantCleanupPending = false
    guard self.operation === operation else {
      (try? result.get())?.closePresentation()
      if !grantReleased { latchCleanupFault() }
      return
    }
    if !grantReleased { latchCleanupFault(operation.custody) }
    if let deferred = operation.deferredRetirement {
      operation.deferredRetirement = nil
      (try? result.get())?.closePresentation()
      retire(
        operation,
        failure: grantReleased ? deferred.failure : .storage,
        invalidateViewing: deferred.invalidateViewing)
      return
    }
    let delivered = grantReleased ? result : .failure(IOSVaultFailure.storage)
    if !grantReleased { (try? result.get())?.closePresentation() }
    operation.ready = delivered
    deliver(operation, delivered)
  }

  /// A failed selected-PIN handoff restores the admitted native review before
  /// the terminal callback. The owner remains exact and cannot be reused as a
  /// signing lease after rollback.
  private func completeSelectedReauthorization(
    _ operation: Operation, intent: IOSVaultReadIntent,
    result: Result<IOSVaultReadResult, IOSVaultFailure>
  ) {
    guard self.operation === operation else { return }
    let released = admission.transition { rollbackSelectedAuthorization(intent) }
    if !released { latchCleanupFault(operation.custody) }
    let delivered = released ? result : .failure(IOSVaultFailure.storage)
    operation.ready = delivered
    deliver(operation, delivered)
  }

  /// Closing the selected-wallet PIN keypad leaves the immutable review live.
  /// This runs only after the exact operation, lifetime and storage owner were
  /// revalidated on main; lifecycle retirement takes the normal abort path.
  private func rollbackSelectedAuthorization(_ intent: IOSVaultReadIntent) -> Bool {
    switch intent {
    case .signingRoundFinish(let owner):
      return owner.rollback(sessions.rollbackRound)
    default:
      return true
    }
  }

  private func start(_ operation: Operation) {
    self.operation = operation
    guard let deadline = operation.ticket.deadline else { return }
    let timer = DispatchWorkItem { [weak self, weak operation] in
      guard let self, let operation, self.operation === operation else { return }
      self.retire(operation, failure: .expired)
    }
    operation.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now()), execute: timer)
  }

  private func deliver(
    _ operation: Operation, _ result: Result<IOSVaultReadResult, IOSVaultFailure>,
    passphraseAttempt: PassphraseAttempt? = nil
  ) {
    precondition(Thread.isMainThread)
    guard self.operation === operation, !operation.delivered else { return }
    if case .read(.passphrase) = operation.intent {
      guard let current = operation.passphraseAttempt, current === passphraseAttempt else { return }
      guard current.isCurrent(now: now) else {
        retire(operation, failure: .expired)
        return
      }
    }
    guard operation.custody.isCurrent else { retire(operation, failure: .cancelled); return }
    if let failure = lifetime.currentFailure(operation.ticket) { retire(operation, failure: failure); return }
    // Secret results publish only while the exact operation remains active.
    guard lifetime.commitIfActive(operation.ticket, { true }) == true else { return }
    switch result {
    case .failure(let failure):
      operation.diagnostics?.fail(failure.diagnosticReason)
      if case .read(.passphrase(let owner)) = operation.intent,
         owner.canRetryAuthentication,
         [.cancelled, .denied, .unavailable].contains(failure) {
        operation.ready = nil
        if let attempt = operation.passphraseAttempt {
          finishPassphraseAttempt(operation, attempt: attempt, result: .failure(failure))
        }
        return
      }
      let invalidateViewing = protectedCustodyFault(operation.intent, failure)
      if invalidateViewing { viewingBootstrap = .invalidated }
      if case .read(.viewingInstall) = operation.intent {
        viewingBootstrap = [.cancelled, .denied, .expired].contains(failure)
          ? .retryRequired(failure) : .invalidated
      }
      if failure == .storage { latchCleanupFault() }
      retire(operation, failure: failure, invalidateViewing: invalidateViewing)
    case .success(.viewingPrepared(let owner, let observation)):
      // Rust has consumed and erased its seed copy. End the protected read and
      // release the platform custody owner before publishing the process view.
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      operation.diagnostics?.mark("viewing-install")
      let committed = admission.transition {
        owner.commit { sessions.viewingInstallCommit($0) }
      }
      lifetime.finishCleanup(released: committed)
      viewingBootstrap = committed ? .ready : .invalidated
      if !committed {
        operation.diagnostics?.fail(IOSVaultFailure.storage.diagnosticReason)
        latchCleanupFault()
      }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.inventory(observation)) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.creationViewingPrepared(let owner)):
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      let committed = admission.transition {
        owner.commit { sessions.viewingInstallCommit($0) }
      }
      lifetime.finishCleanup(released: committed)
      viewingBootstrap = committed ? .ready : .invalidated
      if !committed { latchCleanupFault() }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.created) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.passphrasePrepared(let owner)):
      // The protected query's autorelease scope and borrowed CFData have ended.
      // Release platform custody before publishing the selected process view.
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      operation.passphraseAttempt?.cancel()
      operation.passphraseAttempt?.completion = nil
      operation.passphraseAttempt = nil
      lifetime.beginCleanup(operation.ticket)
      operation.custody.close(released: !hasCleanupFault)
      let committed = admission.transition {
        owner.commit { sessions.commitPassphraseContext($0) }
      }
      lifetime.finishCleanup(released: committed)
      if !committed { latchCleanupFault() }
      let callback = operation.completion
      operation.completion = nil
      callback?(committed ? .success(.passphraseOpened) : .failure(.storage))
      notifyCleanupWaiters()
    case .success(.phrase(let words)):
      guard case .read(.phrase(let owner)) = operation.intent,
            let displayTicket = lifetime.transferToUntimed(operation.ticket) else {
        words.close()
        retire(operation, failure: .cancelled)
        return
      }
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      let callback = operation.completion
      operation.completion = nil
      phraseDisplay = PhraseDisplay(
        ticket: displayTicket, owner: owner, words: words, custody: operation.custody)
      callback?(.success(.phrase(words)))
    case .success(let response):
      operation.ready = nil
      let callback = operation.completion
      operation.completion = nil
      let releaseImmediately: Bool
      switch response {
      case .created, .inventory, .signingRoundReview, .signingRoundResponse, .passphraseOpened:
        releaseImmediately = true
      default: releaseImmediately = false
      }
      if releaseImmediately {
        if case .read(let intent) = operation.intent { intent.closeHandle() }
        self.operation = nil
        lifetime.cancel(operation.ticket)
        operation.timer?.cancel()
        operation.custody.close(released: !hasCleanupFault)
      } else {
        operation.delivered = true
        operation.response = response
      }
      callback?(.success(response))
    }
  }

  private func protectedCustodyFault(_ intent: Intent, _ failure: IOSVaultFailure) -> Bool {
    let performsFreshProtectedRead: Bool
    switch intent {
    case .read(.signingRoundFinish),
         .read(.phrase), .read(.viewingInstall), .read(.passphrase),
         .read(.pqReceiveAddress), .read(.pqAccountQr):
      performsFreshProtectedRead = true
    case .exportAccount(let owner):
      performsFreshProtectedRead = owner.kind == .account
    default:
      performsFreshProtectedRead = false
    }
    guard performsFreshProtectedRead else { return false }
    return [.custodyMissing, .custodyCorrupt, .networkMismatch].contains(failure)
  }

  private func retire(
    _ operation: Operation,
    failure: IOSVaultFailure?,
    invalidateViewing: Bool = false
  ) {
    guard self.operation === operation else { return }
    if let cancel = operation.cancelPhraseRead {
      operation.phraseRead = nil; operation.cancelPhraseRead = nil
      operation.deferredRetirement = (failure, invalidateViewing)
      cancel()
      return
    }
    if operation.selectedGrantCleanupPending || operation.accountAuthorizationPending {
      if operation.accountAuthorizationPending { lifetime.cancel(operation.ticket) }
      if let deferred = operation.deferredRetirement {
        operation.deferredRetirement = (
          failure: deferred.failure ?? failure,
          invalidateViewing: deferred.invalidateViewing || invalidateViewing)
      } else {
        operation.deferredRetirement = (failure, invalidateViewing)
      }
      operation.timer?.cancel()
      return
    }
    if let failure { operation.diagnostics?.fail(failure.diagnosticReason) }
    if case .read(.viewingInstall) = operation.intent {
      let outcome = failure ?? .cancelled
      viewingBootstrap = [.cancelled, .denied, .expired].contains(outcome)
        ? .retryRequired(outcome) : .invalidated
    }
    lifetime.beginCleanup(operation.ticket)
    if case .read(let intent) = operation.intent { intent.closeHandle() }
    self.operation = nil
    operation.timer?.cancel()
    operation.passphraseAttempt?.cancel()
    operation.passphraseAttempt?.completion = nil
    operation.passphraseAttempt = nil
    if case .read(.phrase(let owner)) = operation.intent {
      retiringPhraseId = owner.id
      owner.conceal(failure ?? .cancelled)
    }
    if case .read(.passphrase(let owner)) = operation.intent { retiringPassphraseId = owner.id }
    operation.response?.closePresentation()
    operation.response = nil
    if case .success(let ready)? = operation.ready { ready.closePresentation() }
    operation.ready = nil
    let released = admission.transition { releaseNative(operation.intent) }
    // A fresh custody fault invalidates the process view only after the exact
    // request/install owner has been retired. Invalidating first can collide
    // with that live native owner and turn a classified custody fault into an
    // unrelated cleanup failure.
    let viewingReleased = !invalidateViewing || (released && admission.transition {
      sessions.viewingInvalidate() == 0
    })
    if invalidateViewing, released, !viewingReleased { latchCleanupFault(operation.custody) }
    let callback = operation.completion
    operation.completion = nil
    // Never wait for the C-ABI confirmation lock on the lifecycle/main thread.
    // The serial worker erases borrowed answers after in-flight derivation.
    worker.async {
      if case .create(_, let answers, _) = operation.intent { answers.erase() }
      let rollbackReleased = true
      if case .read(.signingRoundFinish(let owner)) = operation.intent {
        owner.close()
      }
      if case .read(.addressVerify(let input)) = operation.intent { input.close() }
      if case .read(.phrase(let owner)) = operation.intent { owner.close() }
      if case .read(.viewingInstall(let owner)) = operation.intent {
        _ = owner.cancel()
      }
      let exactReleased: Bool
      if case .exportAccount(let owner) = operation.intent { exactReleased = owner.close() }
      else if case .read(.passphrase(let owner)) = operation.intent { exactReleased = owner.cancel() }
      else { exactReleased = true }
      let verifiedRelease = exactReleased && released && rollbackReleased && viewingReleased
      DispatchQueue.main.async {
        self.lifetime.finishCleanup(released: verifiedRelease)
        operation.custody.close(released: verifiedRelease && !self.hasCleanupFault)
        if case .read(.phrase(let owner)) = operation.intent, self.retiringPhraseId == owner.id { self.retiringPhraseId = nil }
        if case .read(.passphrase(let owner)) = operation.intent, self.retiringPassphraseId == owner.id {
          self.retiringPassphraseId = nil
        }
        self.notifyCleanupWaiters()
        if let failure {
          callback?(.failure(self.hasCleanupFault ? .storage : failure))
        }
      }
    }
  }

  private func releaseNative(_ intent: Intent) -> Bool {
    switch intent {
    case .inspect: return true
    case .create(let token, _, let viewing):
      _ = sessions.abortDraft(token)
      return viewing.cancel()
    case .read(.signingRoundReview):
      return true
    case .read(.signingRoundFinish(let owner)):
      owner.close(); return true
    case .read(.phrase(let owner)):
      return owner.withHandle { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    case .read(.networkEntry), .read(.pqReceiveAddress), .read(.pqAccountQr): return true
    case .read(.viewingInstall(let owner)):
      return owner.cancel()
    case .read(.passphrase):
      // The exact token may need bounded Pending/Expired polling while a
      // prepare claim drains. The serial cleanup worker owns that wait.
      return true
    case .exportAccount(let owner):
      return owner.requestCancellation()
    case .read(.addressVerify(let input)):
      return input.withToken { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    }
  }

  private func displayCompletion(_ completion: @escaping Completion) -> NativeCompletion {
    { result in
      switch result {
      case .failure(let failure): completion(.failure(failure))
      case .success(.created): completion(.success(nil))
      case .success(.display(let buffer)): completion(.success(buffer))
      case .success(.address), .success(.phrase), .success(.inventory),
           .success(.signingRoundReview), .success(.signingRoundResponse),
           .success(.viewingPrepared),
           .success(.creationViewingPrepared),
           .success(.passphrasePrepared), .success(.passphraseOpened):
        self.latchCleanupFault()
        completion(.failure(.storage))
      }
    }
  }

  private func notifyCleanupWaiters() {
    if isBusy || cleanupWaiters.isEmpty { return }
    let callbacks = cleanupWaiters
    cleanupWaiters.removeAll()
    let result: Result<Void, IOSVaultFailure> = hasCleanupFault ? .failure(.storage) : .success(())
    callbacks.forEach { $0(result) }
  }
}
