import Foundation
import LocalAuthentication
import Security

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

enum IOSVaultQueries {
  static let payloadBytes = Int(VAULT_LIMIT_VAULT_PAYLOAD_BYTES)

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
