import Darwin
import Foundation
import LocalAuthentication
import Security

enum IOSVaultFailure: Error, Equatable {
  case inactive, busy, cancelled, expired, denied, unavailable
  case recoveryInterrupted, phraseInterrupted, screenCaptureActive, recoveryScreenshotExposure
  case alreadyExists, missing, corrupt, storage, native, invalidInput, passphraseMismatch
  case resourceLimit, unsupportedAddress, consensusBranchExpiry, oneTimeAddressVerificationDisabled
  case unsupportedRequest, unsupportedVersion, roundContinuationUnavailable
  case bindingMismatch, signingFailed
  case backupMismatch, backupExhausted
  case custodyMissing, custodyCorrupt
  /// Request or native-selected transaction network mismatch.
  case networkMismatch
  var channelCode: String {
    switch self {
    case .custodyMissing: return "vault_custody_missing"
    case .custodyCorrupt: return "vault_custody_corrupt"
    case .alreadyExists: return "vault_already_exists"
    case .resourceLimit: return "vault_resource_limit"
    case .unsupportedRequest: return "vault_unsupported_request"
    case .unsupportedVersion: return "vault_unsupported_version"
    case .roundContinuationUnavailable: return "vault_round_continuation_unavailable"
    case .unsupportedAddress: return "vault_unsupported_address"
    case .consensusBranchExpiry: return "vault_consensus_branch_expiry"
    case .oneTimeAddressVerificationDisabled: return "one_time_address_verification_disabled"
    case .networkMismatch: return "vault_network_mismatch"
    case .recoveryInterrupted: return "vault_recovery_interrupted"
    case .phraseInterrupted: return "vault_phrase_interrupted"
    case .screenCaptureActive: return "vault_screen_capture_active"
    case .recoveryScreenshotExposure: return "vault_recovery_screenshot_exposure"
    case .invalidInput: return "vault_invalid_input"
    case .bindingMismatch: return "vault_binding_mismatch"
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
    case 20: return .consensusBranchExpiry
    case 21: return .oneTimeAddressVerificationDisabled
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

/// The fixed Mainnet v3 identity and passcode policy for canonical custody.
struct IOSVaultIdentity: Hashable {
  let service: String
  let account: String
  let marker: Data

  static let bound = IOSVaultIdentity(
    service: "com.chainapsis.seal.vault.v3", account: "bip39-english-24-mainnet-0",
    marker: Data("seal-vault-v3/bip39-english-24/mainnet/0/80/device-passcode".utf8))

  /// The sole fixed custody identity, independent of transaction network.
  static let known: [IOSVaultIdentity] = [bound]
}

enum IOSVaultQueries {
  static let payloadBytes = 80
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
}

/// Called only after native destructive intent and exclusive custody admission.
/// It never retrieves item data, authenticates a secret read or repairs a marker.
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

  static func inspect(keychain: IOSVaultKeychain = IOSSystemVaultKeychain(),
                      expectations: IOSVaultExpectations = IOSFileVaultExpectations.forApp(),
                      network: IOSVaultNetwork = .mainnet) -> Self {
    observe(keychain: keychain, expectations: expectations, network: network).state
  }

  static func observe(keychain: IOSVaultKeychain = IOSSystemVaultKeychain(),
                      expectations: IOSVaultExpectations = IOSFileVaultExpectations.forApp(),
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
      case 3: return .failure(.custodyCorrupt)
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
final class IOSVaultScanHandleOwner {
  private enum State {
    case idle, owned(VaultNativeToken), transferred, closed
    case uncertain(VaultNativeToken?)
  }
  private(set) var lifetime: IOSQrLifetime?
  private let lock = NSLock()
  private let now: () -> TimeInterval
  private let cancel: (VaultNativeToken) -> UInt32
  private var state: State = .idle

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       cancel: @escaping (VaultNativeToken) -> UInt32 = { vault_native_cancel_handle($0) }) {
    self.now = now; self.cancel = cancel
  }

  deinit { _ = close() }

  func beginAdoption() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard case .idle = state else { return false }
    state = .uncertain(nil)
    return true
  }

  func accept(_ result: VaultScanResult) -> Result<Void, IOSVaultFailure> {
    lock.lock()
    defer { lock.unlock() }
    guard case .uncertain(nil) = state else { return .failure(.native) }
    let nonzero = withUnsafeBytes(of: result.handle.bytes) { $0.contains { $0 != 0 } }
    if result.status == 0, nonzero,
       let captured = IOSQrLifetime.capture(
        kind: result.lifetime_kind, remainingMs: result.remaining_ms,
        now: now()) {
      lifetime = captured
      state = .owned(result.handle)
      return .success(())
    }
    if [UInt32(1), 4, 9, 11, 12, 14, 15].contains(result.status), !nonzero {
      state = .closed
      switch result.status {
      case 11: return .failure(.networkMismatch)

      case 14, 15: return .failure(.unavailable)
      default: return .failure(.native)
      }
    }
    state = .uncertain(nonzero ? result.handle : nil)
    return .failure(.storage)
  }

  func copyHandle() -> VaultNativeToken? {
    lock.lock()
    defer { lock.unlock() }
    if case .owned(let handle) = state { return handle }
    return nil
  }

  fileprivate func transfer(matching expected: VaultNativeToken) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard case .owned(let handle) = state,
          withUnsafeBytes(of: handle.bytes, { a in withUnsafeBytes(of: expected.bytes) { a.elementsEqual($0) } })
    else { return false }
    state = .transferred
    return true
  }

  @discardableResult
  func close() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    switch state {
    case .idle, .transferred, .closed:
      state = .closed
      return true
    case .owned(let handle):
      guard [UInt32(0), 2, 5].contains(cancel(handle)) else { return false }
      state = .closed
      return true
    case .uncertain(let handle):
      if let handle { _ = cancel(handle) }
      state = .uncertain(nil)
      return false
    }
  }
}

fileprivate enum IOSVaultReadResult {
  case created
  case inventory(IOSVaultInventoryObservation)
  case display(IOSVaultDisplayBuffer)
  case reviewScan(IOSVaultScanHandleOwner)
  case address(IOSAddressVerificationResult)
  case phrase(IOSPhraseWords)
  case sharedSpendReview(IOSSharedSpendReview)
  case sharedSpendResponse(VaultNativeToken, IOSSharedSpendCanonicalResponse)
  case signingRoundReview(IOSSigningRoundReview, IOSQrLifetime)
  case signingRoundResponse(VaultRoundResponseHandle, IOSQrLifetime)
  case viewingPrepared(IOSViewingInstallOwner, IOSVaultInventoryObservation)
  case creationViewingPrepared(IOSViewingInstallOwner)
  case passphrasePrepared(IOSPassphraseContextOwner)
  case passphraseOpened

  func closePresentation() {
    if case .display(let buffer) = self { buffer.close() }
    if case .address(let result) = self { result.close() }
    if case .phrase(let words) = self { words.close() }
    if case .sharedSpendReview(let review) = self { review.close() }
    if case .sharedSpendResponse(_, let response) = self { response.close() }
    if case .signingRoundReview(let review, _) = self { review.close() }
    if case .viewingPrepared(let owner, _) = self { owner.cancel() }
    if case .creationViewingPrepared(let owner) = self { owner.cancel() }
    if case .passphrasePrepared(let owner) = self { _ = owner.cancel() }
  }
}

enum IOSMonotonicClock {
  static func now() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }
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

private final class IOSSigningLeaseOwner {
  private let lock = NSLock()
  private var token: VaultNativeToken
  private var closed = false
  init(_ token: inout VaultNativeToken) {
    self.token = token
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    if closed { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }
  func close() {
    lock.lock()
    closed = true
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
  }
  func close(abort: (VaultNativeToken) -> UInt32) -> Bool {
    lock.lock()
    guard !closed else { lock.unlock(); return true }
    var copy = token
    lock.unlock()
    let released = [UInt32(0), 5, 6].contains(abort(copy))
    withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    if released { close() }
    return released
  }
  func rollback(_ body: (VaultNativeToken) -> VaultNativeRollbackResult) -> Bool {
    lock.lock()
    guard !closed else { lock.unlock(); return false }
    var copy = token
    closed = true
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(copy).status == 0
  }
  deinit { close() }
}

enum IOSAccountExportKind: UInt32 {
  case account = 1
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
  case sign(IOSSigningLeaseOwner)
  case sharedSpendReview(IOSSharedSpendHandleOwner)
  case sharedSpendFinish(IOSSharedSpendLeaseOwner)
  case signingRoundReview(VaultNativeToken)
  case signingRoundFinish(IOSSigningRoundLeaseOwner)
  case reviewScan(IOSVaultScanHandleOwner, IOSVaultReviewProfile)
  case addressVerify(IOSAddressVerificationInput)
  case phrase(IOSPhraseOwner)
  case viewingInstall(IOSViewingInstallOwner)
  case networkEntry(VaultNativeToken)
  case passphrase(IOSPassphraseContextOwner)
}

struct IOSSelectedReauthorizationRequest {
  let purpose: IOSSelectedReauthorizationPurpose
  let intent: Data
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

enum IOSVaultReviewProfile {
  case ordinary
  case multipleRecipientV1
  case independentTransactionBatchV1
}

private final class IOSVaultStore {
  fileprivate let keychain: IOSVaultKeychain
  private let sessions: IOSVaultNativeSessions
  fileprivate let expectations: IOSVaultExpectations
  fileprivate let multiWallet: IOSMultiWalletStore
  let network: IOSVaultNetwork

  init() {
    keychain = IOSSystemVaultKeychain(); sessions = IOSDirectVaultSessions()
    expectations = IOSFileVaultExpectations.forApp()
    multiWallet = IOSMultiWalletStore()
    self.network = .mainnet
  }

  #if DEBUG
  init(
    testKeychain: IOSVaultKeychain,
    sessions: IOSVaultNativeSessions,
    expectations: IOSVaultExpectations,
    testMultiWallet: IOSMultiWalletStore? = nil
  ) {
    keychain = testKeychain; self.sessions = sessions
    self.expectations = expectations
    multiWallet = testMultiWallet ?? IOSMultiWalletStore(
      roots: IOSWalletRootStore(keychain: testKeychain))
    self.network = .mainnet
  }
  #endif

  func removeConfirmed() -> Result<Void, IOSVaultFailure> {
    IOSVaultRemoval.perform(keychain: keychain, expectations: expectations, network: network)
  }

  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval {
    try IOSVaultStorage.withLock { try expectations.prepareRemoval() }
  }

  func removeConfirmed(prepared: IOSPreparedVaultExpectationRemoval,
                       diagnostics: IOSRetirementDiagnosticTrace? = nil) throws {
    try IOSVaultRemoval.mutateHeld(keychain: keychain, prepared: prepared, network: network, diagnostics: diagnostics)
  }

  /// Resumes only a creation transaction proven by the exact durable journal.
  /// Keychain presence may be interaction-required here; normal inventory still
  /// performs its fresh metadata inspection before custody can be used.
  func reconcilePendingCreation() throws {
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
    case .sharedSpendReview, .signingRoundReview, .reviewScan, .addressVerify:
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
        if case .networkEntry(let token) = intent {
          readIntent = withUnsafeBytes(of: token) { Data($0) }
        } else if case .passphrase(let owner) = intent {
          guard let token = owner.withSubmittedToken({ token in
            withUnsafeBytes(of: token) { Data($0) }
          }) else { return failed(.cancelled) }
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
      if case .networkEntry(let token) = intent {
        guard admission.isCurrent(admissionTicket) else { return failed(.cancelled) }
        let status = vault_network_switch_prepare(token, pointer, IOSVaultQueries.payloadBytes)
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
      if case .sharedSpendReview(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else { return .failure(.cancelled) }
        let reviewed: Result<IOSVaultReadResult, IOSVaultFailure>? = owner.withToken { token in
          let profile = sessions.requestProfile(token)
          guard profile == 1 else { return .failure(.native) }
          var native = sessions.reviewSpend(token)
          var nativeBinding = native.binding
          withUnsafeMutableBytes(of: &native.binding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
          let buffer = IOSSharedSpendReviewBuffer(native)
          guard native.status == 0 else {
            let emptyBinding = withUnsafeBytes(of: nativeBinding) { $0.allSatisfy { $0 == 0 } }
            withUnsafeMutableBytes(of: &nativeBinding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
            guard emptyBinding, buffer.withBytes({ _ in true }) == nil else { return .failure(.storage) }
            switch native.status {
            case 2: return .failure(.cancelled)
            case 5: return .failure(.expired)
            case 11: return .failure(.networkMismatch)
            case 21: return .failure(.oneTimeAddressVerificationDisabled)
            case 22: return .failure(.unsupportedRequest)
            case 23: return .failure(.unsupportedVersion)

            default: return .failure(IOSVaultFailure.ownerFailure(native.status) ?? .native)
            }
          }
          let binding = IOSSharedSpendBinding(taking: &nativeBinding)
          guard binding.handleHex() == IOSSharedSpendBinding.hex(token),
                let review = buffer.withBytes({ IOSSharedSpendReview(bytes: $0, binding: binding) }) ?? nil,
                isCurrent(), admission.isCurrent(admissionTicket), owner.transfer()
          else { binding.close(); return .failure(.cancelled) }
          return .success(.sharedSpendReview(review))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let value)? = reviewed { value.closePresentation() }
          return .failure(.cancelled)
        }
        return reviewed ?? .failure(.cancelled)
      }
      if case .sharedSpendFinish(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else { return .failure(.cancelled) }
        let finished: Result<IOSVaultReadResult, IOSVaultFailure>? = owner.withToken { lease in
          let status = owner.profile.usesGenericNativeLifetime
            ? sessions.status(lease) : sessions.statusSpend(lease)
          guard status == 0 else { return .failure(status == 5 ? .expired : .cancelled) }
          let protected = UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)
          let native = owner.profile.usesGenericNativeLifetime
            ? sessions.finish(lease, protected) : sessions.finishSpend(lease, protected)
          let response = IOSSharedSpendCanonicalResponse(
            native,
            maximumBytes: 64 * 1024
          )
          guard response.status == 0, response.withBytes({ !$0.isEmpty }) == true,
                isCurrent(), admission.isCurrent(admissionTicket),
                let transferred = owner.transfer()
          else {
            switch response.status {
            case 3: return .failure(.custodyCorrupt)
            case 5: return .failure(.expired)
            case 11: return .failure(.networkMismatch)
            case 21: return .failure(.oneTimeAddressVerificationDisabled)
            case 22: return .failure(.unsupportedRequest)
            case 23: return .failure(.unsupportedVersion)

            default: return .failure(IOSVaultFailure.ownerFailure(response.status) ?? .native)
            }
          }
          return .success(.sharedSpendResponse(transferred, response))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let value)? = finished { value.closePresentation() }
          return .failure(.cancelled)
        }
        return finished ?? .failure(.cancelled)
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
          let native = sessions.finishRound(lease, protected)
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
          return .success(.signingRoundResponse(native.response, qrLifetime))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          diagnostics?.mark("signing-admission")
          diagnostics?.fail("cancelled")
          return .failure(.cancelled)
        }
        return finished ?? .failure(.cancelled)
      }
      let result: VaultNativeFinishResult
      switch intent {
      case .sign(let lease):
        guard let finished = lease.withToken({ token -> VaultNativeFinishResult in
          guard vault_native_status(token) == 0 else {
            return VaultNativeFinishResult(status: 5, response: VaultMobileBuffer(data: nil, len: 0))
          }
          return sessions.finish(token, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }) else { return .failure(.cancelled) }
        result = finished
      case .reviewScan(let owner, let profile):
        let accepted: Result<IOSVaultReadResult, IOSVaultFailure>? = admission.dispatch(admissionTicket) {
          guard isCurrent(), owner.beginAdoption() else { return .failure(.cancelled) }
          var scan = sessions.beginReviewScan(profile)
          defer { withUnsafeMutableBytes(of: &scan.handle.bytes) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
          return owner.accept(scan).map { .reviewScan(owner) }
        }
        guard isCurrent() else { return .failure(.cancelled) }
        return accepted ?? .failure(.cancelled)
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
      case .sharedSpendReview, .sharedSpendFinish, .signingRoundReview, .signingRoundFinish,
           .viewingInstall, .networkEntry, .passphrase:
        return .failure(.native)
      }
      let buffer = IOSNativeVaultBuffer(result)
      guard isCurrent() else { return .failure(.cancelled) }
      if case .sign = intent { return buffer.publicResult(maximumBytes: 1536) }
          return buffer.publicResult()
        }
      } catch let failure as IOSVaultFailure {
        return failed(failure.custodyReadFailure)
      } catch {
        return failed(.storage)
      }
    }
  }

  func reviewSharedSpend(
    owner: IOSSharedSpendHandleOwner,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
    let reviewed: Result<IOSVaultReadResult, IOSVaultFailure>? = owner.withToken { token in
      let profile = sessions.requestProfile(token)
      if profile == 4 {
        var native = sessions.reviewIndependentBatch(token)
        var nativeBinding = native.binding
        let emptyAllocation = native.review_json.data == nil && native.review_json.len == 0
        withUnsafeMutableBytes(of: &native.binding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        let buffer = IOSNativeVaultBuffer(
          VaultNativeFinishResult(status: native.status, response: native.review_json))
        native.review_json = VaultMobileBuffer(data: nil, len: 0)
        defer { buffer.close() }
        guard native.status == 0 else {
          let emptyBinding = withUnsafeBytes(of: nativeBinding) { $0.allSatisfy { $0 == 0 } }
          withUnsafeMutableBytes(of: &nativeBinding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
          guard emptyBinding, emptyAllocation else { return .failure(.storage) }
          switch native.status {
          case 2: return .failure(.cancelled)
          case 5: return .failure(.expired)
          case 11: return .failure(.networkMismatch)
          case 14, 15: return .failure(.unavailable)
          case 21: return .failure(.oneTimeAddressVerificationDisabled)
          case 22: return .failure(.unsupportedRequest)
          case 23: return .failure(.unsupportedVersion)
          default: return .failure(IOSVaultFailure.ownerFailure(native.status) ?? .native)
          }
        }
        let binding = IOSSharedSpendBinding(taking: &nativeBinding)
        guard binding.handleHex() == IOSSharedSpendBinding.hex(token),
              let review = buffer.withBytes({ IOSSharedSpendReview(independentBatchBytes: $0, binding: binding) }) ?? nil,
              isCurrent(), admission.isCurrent(admissionTicket), owner.transfer()
        else { binding.close(); return .failure(.cancelled) }
        return .success(.sharedSpendReview(review))
      }
      guard profile == 1 else { return .failure(.native) }
      var native = sessions.reviewSpend(token)
      var nativeBinding = native.binding
      withUnsafeMutableBytes(of: &native.binding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      let buffer = IOSSharedSpendReviewBuffer(native)
      guard native.status == 0 else {
        let emptyBinding = withUnsafeBytes(of: nativeBinding) { $0.allSatisfy { $0 == 0 } }
        withUnsafeMutableBytes(of: &nativeBinding) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        guard emptyBinding, buffer.withBytes({ _ in true }) == nil else { return .failure(.storage) }
        switch native.status {
        case 2: return .failure(.cancelled)
        case 5: return .failure(.expired)
        case 11: return .failure(.networkMismatch)
        case 14, 15: return .failure(.unavailable)
        case 21: return .failure(.oneTimeAddressVerificationDisabled)
        case 22: return .failure(.unsupportedRequest)
        case 23: return .failure(.unsupportedVersion)
        default: return .failure(IOSVaultFailure.ownerFailure(native.status) ?? .native)
        }
      }
      let binding = IOSSharedSpendBinding(taking: &nativeBinding)
      guard binding.handleHex() == IOSSharedSpendBinding.hex(token),
            let review = buffer.withBytes({ IOSSharedSpendReview(bytes: $0, binding: binding) }) ?? nil,
            isCurrent(), admission.isCurrent(admissionTicket), owner.transfer()
      else { binding.close(); return .failure(.cancelled) }
      return .success(.sharedSpendReview(review))
    }
    guard isCurrent(), admission.isCurrent(admissionTicket) else {
      if case .success(let value)? = reviewed { value.closePresentation() }
      return .failure(.cancelled)
    }
    return reviewed ?? .failure(.cancelled)
  }

  func reviewSigningRound(
    token: VaultNativeToken,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
    var native = sessions.reviewRound(token)
    var binding = withUnsafeBytes(of: &native.review_binding) { Array($0) }
    withUnsafeMutableBytes(of: &native.review_binding) { IOSSharedSpendBinding.erase($0) }
    let buffer = IOSSigningRoundReviewBuffer(native)
    guard native.status == 0 else {
      let emptyBinding = binding.allSatisfy { $0 == 0 }
      binding.withUnsafeMutableBytes { IOSSharedSpendBinding.erase($0) }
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
    guard IOSSharedSpendBinding.hex(native.review) == IOSSharedSpendBinding.hex(token),
          let review = buffer.withBytes({ IOSSigningRoundReview(bytes: $0, binding: binding) }) ?? nil,
          let qrLifetime = IOSQrLifetime.capture(
            kind: native.lifetime_kind, remainingMs: native.remaining_ms,
            now: IOSMonotonicClock.now()),
          isCurrent(), admission.isCurrent(admissionTicket)
    else {
      binding.withUnsafeMutableBytes { IOSSharedSpendBinding.erase($0) }
      return .failure(.cancelled)
    }
    return .success(.signingRoundReview(review, qrLifetime))
  }

  func beginReviewScan(
    owner: IOSVaultScanHandleOwner, profile: IOSVaultReviewProfile,
    admission: IOSRustAdmission, admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    let accepted: Result<IOSVaultReadResult, IOSVaultFailure>? = admission.dispatch(admissionTicket) {
      guard isCurrent(), owner.beginAdoption() else { return .failure(.cancelled) }
      var scan = sessions.beginReviewScan(profile)
      defer { withUnsafeMutableBytes(of: &scan.handle.bytes) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      return owner.accept(scan).map { .reviewScan(owner) }
    }
    guard isCurrent() else { return .failure(.cancelled) }
    return accepted ?? .failure(.cancelled)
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
  private let pointer: UnsafeMutablePointer<UInt8>
  private let count: Int
  private let restored: Bool
  private var walletStart: IOSWalletStartChoice

  private init(restored: Void, walletStart: IOSWalletStartChoice) {
    self.restored = true
    self.walletStart = walletStart
    count = 6
    pointer = .allocate(capacity: count)
    pointer.initialize(repeating: 0, count: count)
  }

  static func restoredDraft(walletStart: IOSWalletStartChoice = .none) -> IOSVaultAnswers {
    IOSVaultAnswers(restored: (), walletStart: walletStart)
  }

  var additionMetadata: Data {
    lock.lock()
    defer { lock.unlock() }
    // Creation has no explicit recovery birthday. Restoration replaces this
    // default with the immutable choice owned by its exact recovery draft.
    let origin: UInt8 = restored ? 2 : 1
    return (try? IOSWalletAdditionMetadata(
      origin: origin,
      setupMonth: IOSVaultSetupMonth.local(),
      walletStart: restored ? walletStart : .none).bytes) ?? Data()
  }

  func replaceRestoredWalletStart(_ choice: IOSWalletStartChoice) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard restored else { return false }
    walletStart = choice
    return true
  }

  init?(_ source: UnsafeRawBufferPointer) {
    guard source.count == 6, let base = source.baseAddress else { return nil }
    restored = false
    walletStart = .none
    count = source.count
    pointer = .allocate(capacity: count)
    pointer.initialize(from: base.assumingMemoryBound(to: UInt8.self), count: count)
  }

  deinit {
    erase()
    pointer.deallocate()
  }

  func confirm(_ token: VaultNativeToken) -> IOSNativeVaultBuffer {
    lock.lock()
    defer {
      _ = memset_s(pointer, count, 0, count)
      lock.unlock()
    }
    return IOSNativeVaultBuffer(restored
      ? vault_custody_complete_restore(token)
      : vault_custody_confirm(token, pointer, count))
  }

  func withDraftAnswers<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    if restored {
      return try body(UnsafeBufferPointer(start: nil, count: 0))
    }
    return try body(UnsafeBufferPointer(start: pointer, count: count))
  }

  func erase() {
    lock.lock()
    _ = memset_s(pointer, count, 0, count)
    lock.unlock()
  }
}

protocol IOSVaultNativeSessions {
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func begin(_ binding: VaultNativeBinding) -> VaultNativeLeaseResult
  func beginIndependentBatch(_ binding: VaultNativeBatchBinding) -> VaultNativeLeaseResult
  func beginPhrase() -> VaultPhraseBeginResult
  func beginReviewScan(_ profile: IOSVaultReviewProfile) -> VaultScanResult
  func viewingInstallBegin() -> VaultViewingInstallResult
  func viewingInstallPrepare(_ install: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func viewingInstallCommit(_ install: VaultNativeToken) -> UInt32
  func viewingInstallCancel(_ install: VaultNativeToken) -> UInt32
  func viewingInvalidate() -> UInt32
  func networkWalletRemoved() -> UInt32
  func viewingStatus() -> UInt32
  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32
  func finish(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult
  func renderResponse(_ lease: VaultNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult
  func abortDraft(_ token: VaultNativeToken) -> UInt32
  func abortSigning(_ lease: VaultNativeToken) -> UInt32
  func rollbackSigning(_ lease: VaultNativeToken) -> VaultNativeRollbackResult
  func cancelHandle(_ handle: VaultNativeToken) -> UInt32
  func reset() -> Bool
  func reviewSpend(_ handle: VaultNativeToken) -> VaultSpendReviewResult
  func reviewIndependentBatch(_ handle: VaultNativeToken) -> VaultIndependentBatchReviewResult
  func requestProfile(_ handle: VaultNativeToken) -> UInt32
  func beginSpend(_ binding: VaultSpendBinding) -> VaultNativeLeaseResult
  func status(_ lease: VaultNativeToken) -> UInt32
  func finishSpend(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult
  func renderSpend(_ lease: VaultNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult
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
  func beginPassphraseContextClose() -> VaultPassphraseContextCloseResult
  func commitPassphraseContextClose(_ close: VaultNativeToken) -> UInt32
  func passphraseContextStatus() -> VaultPassphraseContextStateResult
  func phaseSpend(_ token: VaultNativeToken) -> VaultSpendPhaseResult
  func statusSpend(_ lease: VaultNativeToken) -> UInt32
  func abortSpend(_ lease: VaultNativeToken) -> UInt32
  func rollbackSpend(_ lease: VaultNativeToken) -> VaultNativeRollbackResult
  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult
  func approveRound(_ review: VaultNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> VaultRoundLeaseResult
  func finishRound(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultRoundResponseResult
  func rollbackRound(_ lease: VaultNativeToken) -> VaultNativeRollbackResult
  func redisplayRound(_ response: VaultRoundResponseHandle) -> VaultRoundDisplayResult
  func responseFrameRound(_ response: VaultRoundResponseHandle, _ index: UInt32) -> VaultRoundFrameResult
}

/// Direct native custody ABI for sessions that do not substitute it.
extension IOSVaultNativeSessions {
  func rollbackSigning(_ lease: VaultNativeToken) -> VaultNativeRollbackResult { vault_native_rollback(lease) }
  func rollbackSpend(_ lease: VaultNativeToken) -> VaultNativeRollbackResult { vault_spend_rollback(lease) }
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
  func reviewSpend(_ handle: VaultNativeToken) -> VaultSpendReviewResult {
    vault_custody_spend_review(handle)
  }
  func reviewIndependentBatch(_ handle: VaultNativeToken) -> VaultIndependentBatchReviewResult {
    vault_custody_independent_batch_review(handle)
  }
  func requestProfile(_ handle: VaultNativeToken) -> UInt32 { vault_request_profile(handle) }
  func beginSpend(_ binding: VaultSpendBinding) -> VaultNativeLeaseResult { vault_spend_begin(binding) }
  func status(_ lease: VaultNativeToken) -> UInt32 { vault_native_status(lease) }
  func finishSpend(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    vault_custody_spend_finish(lease, protected.baseAddress, protected.count)
  }
  func renderSpend(_ lease: VaultNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult {
    vault_spend_render_response(lease, response.baseAddress, response.count)
  }
  func phaseSpend(_ token: VaultNativeToken) -> VaultSpendPhaseResult { vault_spend_phase(token) }
  func statusSpend(_ lease: VaultNativeToken) -> UInt32 { vault_spend_status(lease) }
  func abortSpend(_ lease: VaultNativeToken) -> UInt32 { vault_spend_abort(lease) }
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
  func beginPassphraseContextClose() -> VaultPassphraseContextCloseResult { vault_passphrase_context_close_begin() }
  func commitPassphraseContextClose(_ close: VaultNativeToken) -> UInt32 {
    vault_passphrase_context_close_commit(close)
  }
  func passphraseContextStatus() -> VaultPassphraseContextStateResult { vault_passphrase_context_status() }
}

private struct IOSDirectVaultSessions: IOSVaultNativeSessions {
  func begin(_ binding: VaultNativeBinding) -> VaultNativeLeaseResult { vault_native_begin(binding) }
  func beginIndependentBatch(_ binding: VaultNativeBatchBinding) -> VaultNativeLeaseResult {
    vault_native_begin_independent_batch(binding)
  }
  func beginPhrase() -> VaultPhraseBeginResult { vault_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile) -> VaultScanResult {
    switch profile {
    case .ordinary:
      vault_custody_begin_review_scan()
    case .multipleRecipientV1:
      vault_custody_begin_multiple_recipient_review_scan()
    case .independentTransactionBatchV1:
      vault_custody_begin_independent_batch_review_scan()
    }
  }
  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    vault_custody_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func finish(_ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult {
    vault_native_finish(lease, protected.baseAddress, protected.count)
  }
  func renderResponse(_ lease: VaultNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult {
    vault_native_render_response(lease, response.baseAddress, response.count)
  }
  func abortDraft(_ token: VaultNativeToken) -> UInt32 { vault_custody_abort(token) }
  func abortSigning(_ lease: VaultNativeToken) -> UInt32 { vault_native_abort(lease, 1) }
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
  typealias Completion = (Result<IOSVaultDisplayBuffer?, IOSVaultFailure>) -> Void
  typealias ScanCompletion = (Result<(IOSVaultScanHandleOwner, IOSQrLifetime), IOSVaultFailure>) -> Void
  typealias PhraseCompletion = (Result<IOSPhraseWords, IOSVaultFailure>) -> Void
  typealias AddressCompletion = (Result<IOSAddressVerificationResult, IOSVaultFailure>) -> Void
  typealias SharedSpendReviewCompletion = (Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void
  typealias SharedSpendFinishCompletion = (Result<(VaultNativeToken, IOSSharedSpendCanonicalResponse), IOSVaultFailure>) -> Void
  typealias SharedSpendRenderCompletion = (Result<IOSSharedSpendFrames, IOSVaultFailure>) -> Void
  typealias SigningRoundReviewCompletion = (Result<(IOSSigningRoundReview, IOSQrLifetime), IOSVaultFailure>) -> Void
  typealias SigningRoundFinishCompletion = (Result<(VaultRoundResponseHandle, IOSQrLifetime), IOSVaultFailure>) -> Void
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
  private let worker = DispatchQueue(label: "com.chainapsis.seal.protected-vault")
  private var operation: Operation?
  private var phraseDisplay: PhraseDisplay?
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var inactiveResetAttempted = false
  private var backgroundCloseAttempted = false
  private var retiringPhraseId: String?
  private var retiringPassphraseId: String?
  private var creationReconciled = false
  private var viewingBootstrap: ViewingBootstrapState = .unattempted
  private final class NetworkActivation {
    let target: IOSVaultNetwork
    let owner: IOSVaultStorageGate.Owner
    let sourceEpoch: UInt64
    let selectionSession: IOSWalletSelectionSession
    let current: () -> Bool
    let deadline: TimeInterval
    var token: VaultNativeToken?
    var generation: Data?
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
    deinit {
      if token != nil { withUnsafeMutableBytes(of: &token!) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    }
  }
  private var networkActivation: NetworkActivation?
  private var passphraseCloseInFlight = false
  private var selectedPassphraseId: String?
  private var selectedReauthorization: SelectedReauthorizationHandler?
  private static let passphraseCloseBudget: TimeInterval = 120
  private static let passphraseActionBudget: TimeInterval = 120

  init(admission: IOSRustAdmission, storageGate: IOSVaultStorageGate = .process) {
    self.admission = admission
    self.storageGate = storageGate
    now = IOSMonotonicClock.now
    lifetime = IOSVaultLifetime(now: IOSMonotonicClock.now)
    store = IOSVaultStore()
    sessions = IOSDirectVaultSessions()
    creationReconciled = reconcileCreationAtStartup()
  }

  #if DEBUG
  private var beforeCreateCommit: (() -> Void)?
  private var beforeReviewScanAdoption: (() -> Void)?
  private var beforeReviewDelivery: (() -> Void)?
  private var beforeAddressDelivery: (() -> Void)?
  private var beforeScanTransferDrain: (() -> Void)?
  private var capturePassphraseAttemptDelivery: ((@escaping () -> Void) -> Void)?
  var beforeSharedSpendResponseRender: ((UnsafeBufferPointer<UInt8>) -> Void)?

  init(testKeychain: IOSVaultKeychain, testExpectations: IOSVaultExpectations,
       admission: IOSRustAdmission = IOSRustAdmission(),
       storageGate: IOSVaultStorageGate = IOSVaultStorageGate(),
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       sessions: IOSVaultNativeSessions? = nil, beforeCreateCommit: (() -> Void)? = nil,
       beforeReviewScanAdoption: (() -> Void)? = nil,
       beforeReviewDelivery: (() -> Void)? = nil, beforeScanTransferDrain: (() -> Void)? = nil,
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
    self.beforeReviewDelivery = beforeReviewDelivery
    self.beforeAddressDelivery = beforeAddressDelivery
    self.beforeScanTransferDrain = beforeScanTransferDrain
    self.capturePassphraseAttemptDelivery = capturePassphraseAttemptDelivery
    store = IOSVaultStore(
      testKeychain: testKeychain, sessions: nativeSessions,
      expectations: testExpectations, testMultiWallet: testMultiWallet)
    creationReconciled = reconcileCreationAtStartup()
  }
  #endif

  @discardableResult
  private func reconcileCreationAtStartup() -> Bool {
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

  var isBusy: Bool { lifetime.isBusy || passphraseCloseInFlight || networkActivation != nil }
  var hasCleanupFault: Bool { lifetime.hasCleanupFault || storageGate.hasCleanupFault }

  func installSelectedReauthorization(_ handler: @escaping SelectedReauthorizationHandler) {
    precondition(Thread.isMainThread)
    selectedReauthorization = handler
  }

  private func selectedReauthorizationRequest(
    for intent: IOSVaultReadIntent
  ) -> IOSSelectedReauthorizationRequest? {
    let purpose: IOSSelectedReauthorizationPurpose
    let token: VaultNativeToken?
    switch intent {
    case .sign(let owner):
      purpose = .ordinarySign
      token = owner.withToken { $0 }
    case .sharedSpendFinish(let owner):
      purpose = .sharedSpendFinish
      token = owner.withToken { $0 }
    case .signingRoundFinish(let owner):
      purpose = .signingRoundFinish
      token = owner.withToken { $0 }
    case .phrase(let owner):
      purpose = .phrase
      token = owner.withHandle { $0 }
    default:
      return nil
    }
    guard var token,
          withUnsafeBytes(of: token, { $0.contains(where: { $0 != 0 }) }) else {
      return IOSSelectedReauthorizationRequest(purpose: purpose, intent: Data())
    }
    defer {
      withUnsafeMutableBytes(of: &token) {
        _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
      }
    }
    return IOSSelectedReauthorizationRequest(
      purpose: purpose, intent: purpose.intent(token: token))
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
    guard !creationReconciled else { return custody }
    do {
      try store.reconcilePendingCreation()
      creationReconciled = true
      return custody
    } catch {
      custody.close(released: false)
      throw IOSVaultFailure.storage
    }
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
      let staged: Result<(IOSVaultInventoryObservation, Data?), IOSVaultFailure>
      do {
        if !use.isCurrent || !scope.current() { throw IOSVaultFailure.cancelled }
        // Bind the current base cache to metadata read by native code only.
        let source = currentStore.multiWallet.observation()
        if source.state == .locked && self.sessions.viewingStatus() == 0 {
          guard try currentStore.multiWallet.selectionSession() == scope.selectionSession else {
            throw IOSVaultFailure.cancelled
          }
          let binding = try currentStore.multiWallet.selectedBinding()
          let status = binding.withUnsafeBytes {
            vault_network_bind_current($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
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
        let begun = scope.generation?.withUnsafeBytes {
          vault_network_switch_begin(target.rawValue, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        } ?? vault_network_switch_begin(target.rawValue, nil, 0)
        guard begun.status == 0 else { finish(.failure(begun.status == 4 ? .busy : .native)); return }
        scope.token = begun.token
        if begun.requires_read == 0 { finish(.success(())); return }
        guard observation.state == .locked, let ticket = self.lifetime.reserve(deadline: scope.deadline) else {
          finish(.failure(.busy)); return
        }
        let custody: Custody
        do { custody = Custody(owner: root, use: try root.acquireUse(), ownsRoot: false) }
        catch { self.lifetime.cancel(ticket); finish(.failure(.busy)); return }
        self.read(ticket: ticket, intent: .networkEntry(begun.token), custody: custody,
          admissionTicket: self.admission.ticket(), diagnostics: diagnostics, protectedStore: targetStore) { result in
          switch result {
          case .success(.inventory): finish(.success(()))
          case .failure(let failure): finish(.failure(failure))
          default: finish(.failure(.native))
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
              vault_network_state().epoch == scope.sourceEpoch, let token = scope.token,
              scope.generation != nil else { throw IOSVaultFailure.cancelled }
        let targetStore = store
        let observed = targetStore.multiWallet.observation()
        if let generation = scope.generation {
          guard observed.state == .locked,
                try targetStore.multiWallet.selectedBinding(
                  networkToken: withUnsafeBytes(of: token) { Data($0) }) == generation
          else { throw IOSVaultFailure.custodyCorrupt }
        } else if observed.state != .empty { throw IOSVaultFailure.custodyCorrupt }
        let status = admission.transition { vault_network_switch_commit(token) }
        guard status == 0 else { throw status == 4 ? IOSVaultFailure.busy : IOSVaultFailure.native }
        scope.token = nil
        viewingBootstrap = .ready
      } catch { outcome = .failure((error as? IOSVaultFailure) ?? .storage) }
    }
    if let token = scope.token {
      let status = admission.transition { vault_network_switch_cancel(token) }
      if ![UInt32(0), 2, 6].contains(status) { scope.owner.block(); outcome = .failure(.storage) }
    }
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

  func willResignActive(allowIdleReset: Bool = true) {
    precondition(Thread.isMainThread)
    let preserveSelectedAuthorization: Bool
    if let operation, !operation.delivered,
       case .read(let intent) = operation.intent,
       selectedReauthorizationRequest(for: intent) != nil {
      preserveSelectedAuthorization = true
    } else {
      preserveSelectedAuthorization = false
    }
    lifetime.willResignActive(
      preserveAdmittedOperation: preserveSelectedAuthorization)
    guard !preserveSelectedAuthorization else { return }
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

  /// Native modal final action only. Once accepted, the serial worker finishes
  /// the removal attempt even across inactivity; it cannot be rolled back.
  /// Preparation and execution run only on the retirement flow's serial queue.
  func prepareRetirement(_ removal: IOSVaultStorageGate.Removal,
                         diagnostics: IOSRetirementDiagnosticTrace? = nil) throws -> IOSPreparedVaultExpectationRemoval {
    guard removal.belongs(to: storageGate) else { throw IOSVaultFailure.storage }
    try removal.requireUncommitted()
    let cleared = admission.transition {
      (try? removal.requireUncommitted()) != nil && sessions.reset()
    }
    guard cleared else { diagnostics?.fail(.sessionReset); removal.block(); throw IOSVaultFailure.storage }
    try removal.requireUncommitted()
    return try store.prepareRemoval()
  }

  func performRetirement(_ removal: IOSVaultStorageGate.Removal,
                         prepared: IOSPreparedVaultExpectationRemoval,
                         diagnostics: IOSRetirementDiagnosticTrace? = nil) throws {
    guard removal.belongs(to: storageGate) else { throw IOSVaultFailure.storage }
    try removal.commit { try store.removeConfirmed(prepared: prepared, diagnostics: diagnostics) }
    let invalidated = admission.transition { sessions.viewingInvalidate() }
    guard invalidated == 0 else {
      diagnostics?.fail(.viewingInvalidate, nativeStatus: invalidated)
      viewingBootstrap = .invalidated
      throw IOSVaultFailure.storage
    }
    viewingBootstrap = .unattempted
  }

  /// Called only after mutation AND the held resource's first close succeeded.
  func confirmRetirement(_ removal: IOSVaultStorageGate.Removal,
                         diagnostics: IOSRetirementDiagnosticTrace? = nil) throws {
    guard removal.belongs(to: storageGate) else { throw IOSVaultFailure.storage }
    try removal.requireCommitted()
    let empty = IOSVaultInventory.observe(keychain: store.keychain, expectations: store.expectations,
                                         retirementDiagnostics: diagnostics)
    guard empty.state == .empty else {
      diagnostics?.fail(.finalInventory)
      removal.block(); throw IOSVaultFailure.storage
    }
    let reset = admission.transition { sessions.networkWalletRemoved() }
    guard reset == 0 else {
      diagnostics?.fail(.networkReset, nativeStatus: reset)
      removal.block(); throw IOSVaultFailure.storage
    }
  }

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

  #if DEBUG
  /// Legacy single-record fixture support for strict native primitive tests.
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

  func finishSigning(binding: VaultNativeBinding, deadline: TimeInterval,
                     completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    _ = finishSigning(
      deadline: deadline, begin: { self.sessions.begin(binding) },
      completion: completion)
  }

  /// The keyless scanner already owns `handle`. The process viewing context
  /// returns only strict public review facts plus the complete native binding;
  /// no protected custody read occurs before review.
  func reviewSharedSpend(handle: VaultNativeToken, deadline: TimeInterval,
                         completion: @escaping SharedSpendReviewCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let currentTime = now()
    guard deadline.isFinite, deadline > currentTime, deadline - currentTime <= 300 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let accepted = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return false }
      let owner = IOSSharedSpendHandleOwner(handle)
      let operation = Operation(ticket: ticket, intent: .read(.sharedSpendReview(owner)), custody: custody) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.sharedSpendReview(let review)): completion(.success(review))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      start(operation)
      worker.async {
        let result = self.store.reviewSharedSpend(
          owner: owner, admission: self.admission, admissionTicket: admissionTicket,
          isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent })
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

  /// Deliberate approval consumes the exact profile-specific binding before
  /// the second fresh protected read. The response remains a native allocation.
  func finishSharedSpend(binding: IOSSharedSpendBinding, deadline _: TimeInterval,
                         completion: @escaping SharedSpendFinishCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      let begunValue: VaultNativeLeaseResult?
      switch binding.profile {
      case .ordinary: begunValue = binding.withValue { sessions.beginSpend($0) }
      case .independentBatch: begunValue = binding.withIndependentBatchValue { sessions.beginIndependentBatch($0) }
      }
      guard var begun = begunValue else { return .inactive }
      defer { withUnsafeMutableBytes(of: &begun.lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begun.lease) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else {
        guard !nonzero else { latchCleanupFault(custody); return .storage }
        switch begun.status {
        case 3: return .bindingMismatch
        case 4: return .busy
        case 5: return .expired
        case 7: return .unavailable
        case 21: return .oneTimeAddressVerificationDisabled
        default: return IOSVaultFailure.ownerFailure(begun.status) ?? .native
        }
      }
      let phase = sessions.phaseSpend(begun.lease)
      guard phase.status == 0, phase.phase == 6,
            let qrLifetime = IOSQrLifetime.capture(
              kind: phase.lifetime_kind, remainingMs: phase.remaining_ms, now: now()),
            let actionDeadline = qrLifetime.protectedActionDeadline(now: now()) else {
        let status = binding.profile.usesGenericNativeLifetime
          ? sessions.abortSigning(begun.lease) : sessions.abortSpend(begun.lease)
        let released = [UInt32(0), 5, 6].contains(status)
        if !released { latchCleanupFault(custody); return .storage }
        return phase.status == 5 ? .expired : .native
      }
      guard let ticket = lifetime.reserve(deadline: actionDeadline) else {
        let status = binding.profile.usesGenericNativeLifetime
          ? sessions.abortSigning(begun.lease) : sessions.abortSpend(begun.lease)
        let released = [UInt32(0), 5, 6].contains(status)
        if !released { latchCleanupFault(custody); return .storage }
        return .inactive
      }
      let owner = IOSSharedSpendLeaseOwner(taking: &begun.lease, profile: binding.profile)
      read(ticket: ticket, intent: .sharedSpendFinish(owner), custody: custody,
           admissionTicket: admissionTicket) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.sharedSpendResponse(let lease, let response)):
          completion(.success((lease, response)))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  /// Rendering is keyless but still runs on the serial native worker under a
  /// counted storage use so retirement cannot race the response owner.
  func renderSharedSpend(lease: VaultNativeToken, response: IOSSharedSpendCanonicalResponse,
                         binding: IOSSharedSpendBinding, deadline: TimeInterval,
                         completion: @escaping SharedSpendRenderCompletion) {
    precondition(Thread.isMainThread)
    guard deadline.isFinite, deadline > now(), deadline - now() <= 120 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let ticket = admission.ticket()
    worker.async {
      let result: Result<IOSSharedSpendFrames, IOSVaultFailure> = response.withBytes { bytes in
        guard custody.isCurrent, self.now() < deadline,
              self.admission.isCurrent(ticket), binding.handleHex() != nil else {
          return .failure(.cancelled)
        }
        #if DEBUG
        self.beforeSharedSpendResponseRender?(bytes)
        #endif
        let native = binding.profile.usesGenericNativeLifetime
          ? self.sessions.renderResponse(lease, bytes) : self.sessions.renderSpend(lease, bytes)
        let display = IOSNativeVaultBuffer(native)
        guard display.status == 0 else {
          switch display.status {
          case 5: return .failure(.expired)
          case 6: return .failure(.cancelled)
          default: return .failure(.native)
          }
        }
        return display.withBytes { output in
          guard let frames = IOSSharedSpendFrames(bytes: output, binding: binding) else {
            return .failure(.native)
          }
          return .success(frames)
        } ?? .failure(.native)
      } ?? .failure(.native)
      DispatchQueue.main.async {
        let current = custody.isCurrent && self.now() < deadline
        if !current, case .success = result { completion(.failure(.cancelled)) }
        else { completion(result) }
        custody.close(released: !self.hasCleanupFault)
      }
    }
  }

  /// Reads only the public process-view projection. This reserves the same
  /// lifecycle/admission boundary as signing without issuing a Keychain query.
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
      let operation = Operation(ticket: ticket, intent: .read(.signingRoundReview(token)),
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
        let result = self.store.reviewSigningRound(
          token: token, admission: self.admission, admissionTicket: admissionTicket,
          isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent })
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

  /// Approval is admitted on main before the one and only protected read.
  func finishSigningRound(review: VaultNativeToken, binding: [UInt8], deadline _: TimeInterval,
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
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      diagnostics.mark("signing-round-approve")
      var begun = binding.withUnsafeBufferPointer { sessions.approveRound(review, $0) }
      defer { withUnsafeMutableBytes(of: &begun.lease) { IOSSharedSpendBinding.erase($0) } }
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
              kind: begun.lifetime_kind, remainingMs: begun.remaining_ms, now: now()),
            let actionDeadline = qrLifetime.protectedActionDeadline(now: now()) else {
        diagnostics.fail("storage", nativeStatus: 0)
        latchCleanupFault(custody); return .storage
      }
      guard let ticket = lifetime.reserve(deadline: actionDeadline) else {
        // The terminal owner retained by IOSSigningRoundCoordinator performs
        // exact cleanup; this lease is never exposed or reused here.
        diagnostics.mark("signing-lifetime")
        diagnostics.fail("inactive", nativeStatus: 0)
        return .inactive
      }
      let owner = IOSSigningRoundLeaseOwner(taking: &begun.lease)
      read(ticket: ticket, intent: .signingRoundFinish(owner), custody: custody,
           admissionTicket: admissionTicket,
           diagnostics: diagnostics) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.signingRoundResponse(let response, let lifetime)):
          completion(.success((response, lifetime)))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure {
      diagnostics.fail(failure.diagnosticReason)
      completion(.failure(failure))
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
    guard fence.isCurrent, (0..<metadata.frameCount).contains(index),
      originalLifetime.failure(now: now()) == nil else {
      diagnostics.fail("cancelled")
      completion(.failure(.cancelled)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let ticket = admission.ticket()
    worker.async {
      let parsed: Result<(IOSSharedSpendFrame, IOSQrLifetime), IOSVaultFailure>
      if custody.isCurrent, fence.isCurrent, self.admission.isCurrent(ticket),
        originalLifetime.failure(now: self.now()) == nil {
        diagnostics.mark("signing-response-frame-0")
        let buffer = IOSSigningRoundFrameBuffer(self.sessions.responseFrameRound(response, UInt32(index)))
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
    worker.async {
      guard custody.isCurrent, self.now() < deadline, self.admission.isCurrent(ticket) else {
        diagnostics.fail("cancelled")
        DispatchQueue.main.async { custody.close(released: !self.hasCleanupFault); completion(.failure(.cancelled)) }
        return
      }
      let native = self.sessions.redisplayRound(response)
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

  func finishIndependentBatch(binding: VaultNativeBatchBinding, deadline: TimeInterval,
                              completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    _ = finishSigning(
      deadline: deadline, begin: { self.sessions.beginIndependentBatch(binding) },
      completion: completion)
  }

  @discardableResult
  private func finishSigning(deadline: TimeInterval, begin: () -> VaultNativeLeaseResult,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> Bool {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return false }
    let currentTime = now()
    guard deadline.isFinite, deadline > currentTime, deadline - currentTime <= 120 else {
      completion(.failure(.expired)); return false
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return false }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return .inactive }
      var lease = begin()
      defer { withUnsafeMutableBytes(of: &lease.lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let emptyToken = withUnsafeBytes(of: lease.lease.bytes) { $0.allSatisfy { $0 == 0 } }
      if (lease.status == 0 && emptyToken) || (lease.status != 0 && !emptyToken) {
        lifetime.cancel(ticket)
        latchCleanupFault(custody)
        return .storage
      }
      guard lease.status == 0 else {
        lifetime.cancel(ticket)
        switch lease.status {
        case 1: return .invalidInput
        case 2: return .native
        case 3: return .bindingMismatch
        case 4: return .busy
        case 5: return .expired
        case 7: return .unavailable
        default:
          // Without an exact lease, uncertain ownership cannot justify reset.
          latchCleanupFault(custody)
          return .storage
        }
      }
      read(ticket: ticket, intent: .sign(IOSSigningLeaseOwner(&lease.lease)), custody: custody,
           admissionTicket: admissionTicket) { result in
        completion(result.map { _ in () })
      }
      retained = true
      return nil
    }
    if let failure {
      completion(.failure(failure))
      return false
    }
    return retained
  }

  // Sign-ready exposes no raw allocation. Move it once to the serial worker;
  // the exact lease and original ticket remain owned until display retirement.
  func renderSigningResponse(completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard let operation, operation.delivered, operation.responseStage == .raw,
          case .read(.sign(let lease)) = operation.intent,
          case .display(let raw)? = operation.response else { completion(.failure(.busy)); return }
    operation.completion = displayCompletion(completion)
    guard operation.custody.isCurrent else { retire(operation, failure: .cancelled); return }
    guard lifetime.commitIfActive(operation.ticket, { true }) == true else {
      retire(operation, failure: lifetime.currentFailure(operation.ticket) ?? .inactive); return
    }
    operation.response = nil
    operation.delivered = false
    operation.responseStage = .rendering
    worker.async {
      let result: Result<IOSVaultReadResult, IOSVaultFailure> = raw.withBytes { bytes in
        guard self.lifetime.isCurrent(operation.ticket), operation.custody.isCurrent,
              bytes.count <= 1536 else { return .failure(.cancelled) }
        return lease.withToken { token in
          IOSNativeVaultBuffer(self.sessions.renderResponse(token, bytes)).publicResult(maximumBytes: 96 * 1024)
        } ?? .failure(.cancelled)
      } ?? .failure(.native)
      raw.close()
      DispatchQueue.main.async {
        guard self.operation === operation, operation.responseStage == .rendering else {
          (try? result.get())?.closePresentation(); return
        }
        operation.responseStage = .display
        operation.ready = result
        self.deliver(operation, result)
      }
    }
  }

  func exportAccount(id: String, completion: @escaping AccountExportCompletion) {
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
        sessions.beginAccountExport(.account, $0)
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
        id: id, kind: .account, deadline: actionDeadline, token: &begin.lease,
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

  private func discloseAccount(
    ticket: IOSVaultLifetime.Ticket, owner: IOSAccountExportOwner, custody: Custody,
    admissionTicket: IOSRustAdmission.Ticket, completion: @escaping NativeCompletion
  ) {
    let operation = Operation(ticket: ticket, intent: .exportAccount(owner),
      custody: custody, completion: completion)
    start(operation)
    worker.async {
      let result: Result<IOSVaultReadResult, IOSVaultFailure> = {
        guard self.lifetime.isCurrent(ticket), custody.isCurrent,
              self.admission.isCurrent(admissionTicket), self.now() < owner.deadline
        else { return .failure(.cancelled) }
        guard let finished = owner.finish({ self.sessions.finishAccountExport($0) })
        else { return .failure(.cancelled) }
        let pairing = IOSNativeVaultBuffer(finished.result)
        defer { pairing.close() }
        guard finished.publish else { return .failure(.cancelled) }
        guard pairing.status == 0 else { return pairing.publicResult() }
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
    case 0?: startPassphraseAuthentication(operation, attempt: attempt)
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

  func passphraseContextKind() -> IOSPassphraseContextKind {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { return .unavailable }
    let ticket = admission.ticket()
    guard var state = admission.dispatch(ticket, { sessions.passphraseContextStatus() }) else { return .unavailable }
    defer { withUnsafeMutableBytes(of: &state) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard state.status == 0 else { return .unavailable }
    switch state.kind {
    case 1:
      selectedPassphraseId = nil
      return .base
    case 2:
      return selectedPassphraseId == nil ? .unavailable : .passphrase
    default: return .unavailable
    }
  }

  func closePassphraseContext(completion: ((Result<Bool, IOSVaultFailure>) -> Void)?) {
    precondition(Thread.isMainThread)
    guard !passphraseCloseInFlight else { completion?(.failure(.busy)); return }
    if let operation, case .read(.passphrase) = operation.intent {
      cleanupWaiters.append { completion?($0.map { true }) }
      retire(operation, failure: .cancelled)
      return
    }
    guard operation == nil else { completion?(.failure(.busy)); return }
    let closingId = selectedPassphraseId
    var begun = admission.transition { sessions.beginPassphraseContextClose() }
    let nonzero = withUnsafeBytes(of: begun.close) { $0.contains { $0 != 0 } }
    guard begun.status == 0, nonzero else {
      withUnsafeMutableBytes(of: &begun.close) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      if begun.status == 15, !nonzero, closingId == nil {
        completion?(.success(false))
      } else {
        latchCleanupFault()
        completion?(.failure(.storage))
      }
      return
    }
    passphraseCloseInFlight = true
    let closeDeadline = now() + Self.passphraseCloseBudget
    worker.async {
      var status = self.sessions.commitPassphraseContextClose(begun.close)
      while status == 4, self.now() < closeDeadline {
        Thread.sleep(forTimeInterval: min(0.01, max(0, closeDeadline - self.now())))
        status = self.sessions.commitPassphraseContextClose(begun.close)
      }
      withUnsafeMutableBytes(of: &begun.close) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      DispatchQueue.main.async {
        self.passphraseCloseInFlight = false
        let released = status == 0
        if released, self.selectedPassphraseId == closingId { self.selectedPassphraseId = nil }
        if !released { self.latchCleanupFault() }
        completion?(released ? .success(true) : .failure(.storage))
        self.notifyCleanupWaiters()
      }
    }
  }

  func revealPhrase(id: String, conceal: @escaping (IOSVaultFailure) -> Void,
                    diagnostics: IOSPhraseDiagnosticTrace? = nil,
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
           diagnostics: diagnostics) { result in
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

  func beginReviewScan(completion: @escaping ScanCompletion) {
    beginReviewScan(profile: .ordinary, completion: completion)
  }

  /// Native product admission only. No Flutter channel calls this method.
  func beginMultipleRecipientReviewScan(completion: @escaping ScanCompletion) {
    beginReviewScan(profile: .multipleRecipientV1, completion: completion)
  }

  func beginIndependentBatchReviewScan(completion: @escaping ScanCompletion) {
    beginReviewScan(profile: .independentTransactionBatchV1, completion: completion)
  }

  private func beginReviewScan(
    profile: IOSVaultReviewProfile,
    completion: @escaping ScanCompletion
  ) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let accepted = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: now() + 120) else { return false }
      let owner = IOSVaultScanHandleOwner(now: now, cancel: sessions.cancelHandle)
      let operation = Operation(ticket: ticket, intent: .read(.reviewScan(owner, profile)), custody: custody) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.reviewScan(let owner)):
          guard let captured = owner.lifetime else {
            self.latchCleanupFault(); completion(.failure(.storage)); return
          }
          completion(.success((owner, captured)))
        case .success:
          self.latchCleanupFault()
          completion(.failure(.storage))
        }
      }
      start(operation)
      worker.async {
        #if DEBUG
        if let hook = self.beforeReviewScanAdoption {
          _ = self.admission.isCurrent(admissionTicket)
          hook()
        }
        #endif
        let result = self.store.beginReviewScan(
          owner: owner, profile: profile, admission: self.admission, admissionTicket: admissionTicket,
          isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent })
        #if DEBUG
        self.beforeReviewDelivery?()
        #endif
        DispatchQueue.main.async {
          guard self.operation === operation else { return }
          operation.ready = result
          self.deliver(operation, result)
        }
      }
      return true
    }
    if !accepted { custody.close(released: !hasCleanupFault); completion(.failure(.inactive)) }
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

  // The destination must already retain this exact handle and deadline. Moving
  // viewing ownership does not approve the request or authorize seed retrieval.
  func transferReviewScan(handle: VaultNativeToken, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let operation, operation.delivered,
          case .reviewScan(let owner)? = operation.response else { completion(.failure(.cancelled)); return }
    guard operation.custody.isCurrent else {
      cleanupWaiters.append { completion($0.flatMap { .failure(.cancelled) }) }
      retire(operation, failure: .cancelled); return
    }
    guard let transferred = lifetime.commitIfActive(operation.ticket, { owner.transfer(matching: handle) }) else {
      let failure = lifetime.currentFailure(operation.ticket) ?? .cancelled
      cleanupWaiters.append { cleanup in
        if case .failure = cleanup { completion(.failure(.storage)) }
        else { completion(.failure(failure)) }
      }
      retire(operation, failure: failure)
      return
    }
    guard transferred else { completion(.failure(.cancelled)); return }
    lifetime.beginCleanup(operation.ticket)
    self.operation = nil
    operation.response = nil
    operation.ready = nil
    operation.timer?.cancel()
    worker.async {
      #if DEBUG
      self.beforeScanTransferDrain?()
      #endif
      let released = owner.close()
      DispatchQueue.main.async {
        self.lifetime.finishCleanup(released: released)
        operation.custody.close(released: released && !self.hasCleanupFault)
        completion(self.hasCleanupFault ? .failure(.storage) : .success(()))
        self.notifyCleanupWaiters()
      }
    }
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
        if case .reviewScan = intent { self.beforeReviewDelivery?() }
        if case .addressVerify = intent { self.beforeAddressDelivery?() }
        #endif
        DispatchQueue.main.async {
          self.finishSelectedRead(
            operation, result: result, grantReleased: grantReleased)
        }
      }
    }
    guard let request = selectedReauthorizationRequest(for: intent) else {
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
          dispatchRead(request.intent, grant)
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
    case .failure:
      retire(operation, failure: lifetime.currentFailure(operation.ticket) ?? .cancelled)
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
              ? (self.lifetime.currentFailure(operation.ticket) ?? .cancelled)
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
    case .sign(let owner):
      return owner.rollback(sessions.rollbackSigning)
    case .sharedSpendFinish(let owner):
      return owner.rollback { lease in
        owner.profile.usesGenericNativeLifetime
          ? sessions.rollbackSigning(lease)
          : sessions.rollbackSpend(lease)
      }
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
      if committed { selectedPassphraseId = owner.id }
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
      case .created, .inventory, .sharedSpendReview, .sharedSpendResponse,
           .signingRoundReview, .signingRoundResponse, .passphraseOpened:
        releaseImmediately = true
      default: releaseImmediately = false
      }
      if releaseImmediately {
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
    case .read(.sign), .read(.sharedSpendFinish), .read(.signingRoundFinish),
         .read(.phrase), .read(.viewingInstall), .read(.passphrase):
      performsFreshProtectedRead = true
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
    if operation.selectedGrantCleanupPending {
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
      if case .read(.sign(let lease)) = operation.intent { lease.close() }
      if case .read(.sharedSpendReview(let owner)) = operation.intent {
        _ = owner.close(cancel: self.sessions.cancelHandle)
      }
      let rollbackReleased = true
      if case .read(.sharedSpendFinish(let owner)) = operation.intent {
        _ = self.closeSharedSpend(owner)
      }
      if case .read(.signingRoundFinish(let owner)) = operation.intent {
        owner.close()
      }
      if case .read(.addressVerify(let input)) = operation.intent { input.close() }
      if case .read(.phrase(let owner)) = operation.intent { owner.close() }
      if case .read(.viewingInstall(let owner)) = operation.intent {
        _ = owner.cancel()
      }
      let exactReleased: Bool
      if case .read(.reviewScan(let owner, _)) = operation.intent { exactReleased = owner.close() }
      else if case .exportAccount(let owner) = operation.intent { exactReleased = owner.close() }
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
    case .read(.sign(let lease)):
      // A selected-PIN failure may already have rolled this exact lease back
      // to its immutable review. Otherwise abort the admitted lease normally.
      return lease.close(abort: sessions.abortSigning)
    case .read(.sharedSpendReview(let owner)):
      return owner.close(cancel: sessions.cancelHandle)
    case .read(.sharedSpendFinish(let owner)):
      return closeSharedSpend(owner)
    case .read(.signingRoundReview):
      return true
    case .read(.signingRoundFinish(let owner)):
      owner.close(); return true
    case .read(.phrase(let owner)):
      return owner.withHandle { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    case .read(.networkEntry): return true
    case .read(.viewingInstall(let owner)):
      return owner.cancel()
    case .read(.passphrase):
      // The exact token may need bounded Pending/Expired polling while a
      // prepare claim drains. The serial cleanup worker owns that wait.
      return true
    case .exportAccount(let owner):
      return owner.requestCancellation()
    case .read(.reviewScan): return true
    case .read(.addressVerify(let input)):
      return input.withToken { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    }
  }

  private func closeSharedSpend(_ owner: IOSSharedSpendLeaseOwner) -> Bool {
    owner.close { lease in
      owner.profile.usesGenericNativeLifetime ? sessions.abortSigning(lease) : sessions.abortSpend(lease)
    }
  }

  private func displayCompletion(_ completion: @escaping Completion) -> NativeCompletion {
    { result in
      switch result {
      case .failure(let failure): completion(.failure(failure))
      case .success(.created): completion(.success(nil))
      case .success(.display(let buffer)): completion(.success(buffer))
      case .success(.reviewScan), .success(.address), .success(.phrase), .success(.inventory),
           .success(.sharedSpendReview), .success(.sharedSpendResponse),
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
