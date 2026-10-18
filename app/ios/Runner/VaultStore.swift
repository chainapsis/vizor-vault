import Darwin
import Foundation
import LocalAuthentication
import Security

enum IOSVaultFailure: Error, Equatable {
  case inactive, busy, cancelled, expired, denied, unavailable, authenticationRequired
  case alreadyExists, missing, corrupt, storage, native, invalidInput, passphraseMismatch
  case resourceLimit, unsupportedAddress
  case custodyMissing, custodyCorrupt
  /// Valid custody for another network or an unbound form this build cannot use.
  case networkMismatch
  /// The deployed legacy record on a mainnet build: only adoption may use it.
  case adoptionRequired
  /// The adoption commit point passed; legacy retirement awaits reconciliation.
  case adoptionIncomplete
  /// The commit outcome is unknown in this process; restart inventory decides.
  case adoptionUncertain
  /// The installation is already bound to this build and has no legacy residue.
  case adoptionNotRequired

  var channelCode: String {
    switch self {
    case .custodyMissing: return "vault_custody_missing"
    case .custodyCorrupt: return "vault_custody_corrupt"
    case .alreadyExists: return "vault_already_exists"
    case .resourceLimit: return "vault_resource_limit"
    case .unsupportedAddress: return "vault_unsupported_address"
    case .networkMismatch: return "vault_network_mismatch"
    case .adoptionRequired: return "vault_adoption_required"
    case .adoptionIncomplete: return "vault_adoption_incomplete"
    case .adoptionUncertain: return "vault_adoption_uncertain"
    case .adoptionNotRequired: return "vault_adoption_not_required"
    case .authenticationRequired: return "vault_authentication_required"
    case .invalidInput: return "vault_invalid_input"
    case .passphraseMismatch: return "vault_passphrase_mismatch"
    default: return "vault_\(self)"
    }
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

private struct IOSSystemVaultKeychain: IOSVaultKeychain {
  func add(_ query: CFDictionary) -> OSStatus { SecItemAdd(query, nil) }
  func delete(_ query: CFDictionary) -> OSStatus { SecItemDelete(query) }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query, &value)
    return (status, value)
  }
}

/// The build-selected protocol network (`seal_signer_network` wire values).
/// Storage binds to it; Flutter and scanned data never select it.
enum IOSVaultNetwork: UInt32 {
  case mainnet = 1, testnet = 2

  var label: String { self == .mainnet ? "mainnet" : "testnet" }

  static let selected: IOSVaultNetwork = {
    guard let network = IOSVaultNetwork(rawValue: seal_signer_network()) else {
      preconditionFailure("The native library selects exactly one supported network.")
    }
    return network
  }()
}

/// Keychain identity and policy marker for one custody form. The legacy and
/// user-presence identities remain fixed so removal can identify
/// deployed custody without silently changing its protection policy. New
/// custody uses the device-passcode identity only.
struct IOSVaultIdentity: Hashable {
  let service: String
  let account: String
  let marker: Data

  static let legacy = IOSVaultIdentity(
    service: "com.chainapsis.seal.vault.v1", account: "bip39-english-24-testnet-0",
    marker: Data("seal-vault-v1/bip39-english-24/testnet/0/80/user-presence".utf8))

  static func userPresenceBound(_ network: IOSVaultNetwork) -> IOSVaultIdentity {
    IOSVaultIdentity(
      service: "com.chainapsis.seal.vault.v2", account: "bip39-english-24-\(network.label)-0",
      marker: Data("seal-vault-v2/bip39-english-24/\(network.label)/0/80/user-presence".utf8))
  }

  static func bound(_ network: IOSVaultNetwork) -> IOSVaultIdentity {
    IOSVaultIdentity(
      service: "com.chainapsis.seal.vault.v3", account: "bip39-english-24-\(network.label)-0",
      marker: Data("seal-vault-v3/bip39-english-24/\(network.label)/0/80/device-passcode".utf8))
  }

  /// The complete fixed identity universe owned by this app. Never widen this
  /// into a service scan: an unknown Keychain item is not ours to inspect.
  static let known: [IOSVaultIdentity] = [
    legacy,
    userPresenceBound(.mainnet), userPresenceBound(.testnet),
    bound(.mainnet), bound(.testnet),
  ]
}

enum IOSVaultQueries {
  static let payloadBytes = 80
  /// The bound policy marker for this build's network.
  static var policyMarker: Data { IOSVaultIdentity.bound(.selected).marker }

  /// The bound identity for this build's network.
  static func identity() -> [String: Any] { identity(.bound(.selected)) }

  static func identity(_ value: IOSVaultIdentity) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: value.service,
      kSecAttrAccount as String: value.account,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  /// New custody is usable only through the device passcode. Deployed
  /// user-presence items keep their original ACL and are never rewritten here.
  static func addition(_ value: CFData, context: LAContext,
                       identity target: IOSVaultIdentity = .bound(.selected)) -> CFDictionary? {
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

  static func retrieval(context: LAContext, identity target: IOSVaultIdentity = .bound(.selected)) -> CFDictionary {
    var query = identity(target)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnData as String] = true
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func inventory(context: LAContext, identity target: IOSVaultIdentity = .bound(.selected)) -> CFDictionary {
    var query = identity(target)
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func removal(context: LAContext, identity target: IOSVaultIdentity = .bound(.selected)) -> CFDictionary {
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
  static func presentIdentities(_ keychain: IOSVaultKeychain) throws -> Set<IOSVaultIdentity> {
    var present: Set<IOSVaultIdentity> = []
    for identity in IOSVaultIdentity.known {
      let context = LAContext()
      context.interactionNotAllowed = true
      context.touchIDAuthenticationAllowableReuseDuration = 0
      defer { context.invalidate() }
      switch keychain.copy(inventory(context: context, identity: identity)).0 {
      case errSecItemNotFound: continue
      case errSecSuccess, errSecInteractionNotAllowed: present.insert(identity)
      default: throw IOSVaultFailure.unavailable
      }
    }
    return present
  }
}

/// Called only after native destructive intent and exclusive custody admission.
/// It never retrieves item data, authenticates a secret read or repairs a marker.
enum IOSVaultRemoval {
  static func perform(keychain: IOSVaultKeychain, expectations: IOSVaultExpectations) -> Result<Void, IOSVaultFailure> {
    let prepared: IOSPreparedVaultExpectationRemoval
    do { prepared = try IOSVaultStorage.withLock { try expectations.prepareRemoval() } }
    catch IOSVaultFailure.missing { return .failure(.missing) }
    catch { return .failure(.storage) }
    return perform(keychain: keychain, prepared: prepared)
  }

  static func perform(keychain: IOSVaultKeychain, prepared: IOSPreparedVaultExpectationRemoval) -> Result<Void, IOSVaultFailure> {
    IOSVaultStorage.withLock {
      do {
        try mutateLocked(keychain: keychain, prepared: prepared)
        try prepared.close()
        return .success(())
      } catch {
        try? prepared.close()
        return .failure(.storage)
      }
    }
  }

  /// The retirement flow owns the first and only descriptor-close result.
  static func mutateHeld(keychain: IOSVaultKeychain, prepared: IOSPreparedVaultExpectationRemoval) throws {
    try IOSVaultStorage.withLock { try mutateLocked(keychain: keychain, prepared: prepared) }
  }

  private static func mutateLocked(keychain: IOSVaultKeychain, prepared: IOSPreparedVaultExpectationRemoval) throws {
    try prepared.requireCurrent()
    let identities: Set<IOSVaultIdentity>
    do { identities = try IOSVaultQueries.presentIdentities(keychain) }
    catch { throw IOSVaultFailure.storage }
    for identity in IOSVaultIdentity.known where identities.contains(identity) {
      let context = LAContext()
      context.interactionNotAllowed = true
      context.touchIDAuthenticationAllowableReuseDuration = 0
      defer { context.invalidate() }
      let status = keychain.delete(IOSVaultQueries.removal(context: context, identity: identity))
      guard status == errSecSuccess || status == errSecItemNotFound else { throw IOSVaultFailure.storage }
      try requireAbsent(keychain, identity)
    }
    // A fixed identity that appeared or could not be proven absent must not be
    // orphaned by removing the marker.
    for identity in IOSVaultIdentity.known { try requireAbsent(keychain, identity) }
    // The installation expectation is the last persistent item removed.
    try prepared.removeVerified()
    try prepared.requireAbsent()
    for identity in IOSVaultIdentity.known { try requireAbsent(keychain, identity) }
  }

  private static func requireAbsent(_ keychain: IOSVaultKeychain, _ identity: IOSVaultIdentity) throws {
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    let (status, result) = keychain.copy(IOSVaultQueries.inventory(context: context, identity: identity))
    guard status == errSecItemNotFound, result == nil else { throw IOSVaultFailure.storage }
  }
}

enum IOSVaultInspectionIssue: String {
  case markerCorrupt = "IOS-M01", markerUnavailable = "IOS-M02", markerMissing = "IOS-M03"
  case keychainMissing = "IOS-K01", keychainCorrupt = "IOS-K02"
  case interactionRequired = "IOS-K03", keychainUnavailable = "IOS-K04", keychainFailure = "IOS-K05"
  case attributesInvalid = "IOS-A00", serviceMismatch = "IOS-A01", accountMismatch = "IOS-A02"
  case synchronizationMismatch = "IOS-A03", accessibilityMismatch = "IOS-A04"
  case policyMismatch = "IOS-A05", unexpectedData = "IOS-A06", accessControlMismatch = "IOS-A07"
  case legacyNotAdoptable = "IOS-N02", legacyResidue = "IOS-N03", foreignNetwork = "IOS-N04"
  case unexpectedIdentity = "IOS-N05", legacyProtection = "IOS-N06"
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
    if state == .networkMismatch, recoveryEligible {
      value["profile"] = "ios-keychain-device-passcode"
    }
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
  /// A deployed legacy item is classified separately and never read through
  /// the passcode-only production policy.
  case adoptionRequired
  /// The adoption commit point passed and a legacy item remains. Normal use
  /// stays blocked until the explicit adoption intent reconciles it.
  case adoptionIncomplete
  /// Custody exists for another network or in a form this build cannot adopt.
  case networkMismatch

  var wire: [String: Any] {
    var value: [String: Any] = ["version": 1, "state": rawValue]
    if self == .locked {
      value["profile"] = "ios-keychain-device-passcode"
    } else if [.adoptionRequired, .adoptionIncomplete].contains(self) {
      value["profile"] = "ios-keychain-user-presence"
    }
    return value
  }

  static func inspect(keychain: IOSVaultKeychain = IOSSystemVaultKeychain(),
                      expectations: IOSVaultExpectations = IOSFileVaultExpectations.forApp(),
                      network: IOSVaultNetwork = .selected) -> Self {
    observe(keychain: keychain, expectations: expectations, network: network).state
  }

  static func observe(keychain: IOSVaultKeychain = IOSSystemVaultKeychain(),
                      expectations: IOSVaultExpectations = IOSFileVaultExpectations.forApp(),
                      network: IOSVaultNetwork = .selected) -> IOSVaultInventoryObservation {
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
                   readForm: { try expectations.readForm() })
    }
  }

  /// The exact native owner supplies a fresh context and handles cancellation.
  /// Never hold the storage lock while Keychain may present authentication UI.
  static func observeAuthenticated(keychain: IOSVaultKeychain,
                                   expectations: IOSVaultExpectations,
                                   context: LAContext,
                                   network: IOSVaultNetwork = .selected) -> Result<IOSVaultInventoryObservation, IOSVaultFailure> {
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
    guard [.locked, .adoptionRequired, .adoptionIncomplete].contains(observed.state) else {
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
                                   providerStatus: (OSStatus) -> Void = { _ in }) -> IOSVaultInventoryObservation {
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
    case .bound(let bound, let adopted)?:
      let expected = IOSVaultIdentity.bound(bound)
      let deployed = IOSVaultIdentity.userPresenceBound(bound)
      if !present.contains(expected), present == [deployed] {
        return IOSVaultInventoryObservation(.unavailable, .legacyProtection)
      }
      guard present.contains(expected) else {
        return present.isEmpty
          ? IOSVaultInventoryObservation(.missing, .keychainMissing)
          : IOSVaultInventoryObservation(.inconsistent, .unexpectedIdentity)
      }
      let observed = inspectItem(keychain: keychain, context: context, identity: expected,
                                 providerStatus: providerStatus)
      let extras = present.subtracting([expected])
      if adopted, extras == [.legacy], bound == network {
        return IOSVaultInventoryObservation(.adoptionIncomplete, .legacyResidue)
      }
      guard extras.isEmpty else {
        return IOSVaultInventoryObservation(.inconsistent, .unexpectedIdentity)
      }
      // Some OS versions will enumerate the exact fixed identity but require
      // interaction before returning its access-control attributes. The marker,
      // identity universe and process viewing generation still determine the
      // cold/Ready decision; this never substitutes for the protected read.
      if observed.state == .unavailable, observed.issue == .interactionRequired {
        return bound == network
          ? IOSVaultInventoryObservation(.locked, recoveryEligible: true)
          : IOSVaultInventoryObservation(.networkMismatch, .foreignNetwork, recoveryEligible: true)
      }
      guard observed.state == .locked else { return observed }
      return bound == network
        ? IOSVaultInventoryObservation(.locked, recoveryEligible: true)
        : IOSVaultInventoryObservation(.networkMismatch, .foreignNetwork, recoveryEligible: true)
    case .legacy?:
      guard present.contains(.legacy) else {
        return present.isEmpty
          ? IOSVaultInventoryObservation(.missing, .keychainMissing)
          : IOSVaultInventoryObservation(.inconsistent, .unexpectedIdentity)
      }
      let observed = inspectItem(keychain: keychain, context: context, identity: .legacy,
                                 providerStatus: providerStatus)
      if observed.state == .unavailable, observed.issue == .interactionRequired {
        return IOSVaultInventoryObservation(.unavailable, .legacyProtection)
      }
      guard observed.state == .locked else { return observed }
      let extras = present.subtracting([.legacy])
      // A prior, interrupted adoption may have staged the exact Mainnet
      // identity. It remains non-authoritative and must be proven by the next
      // explicit adoption intent before commit.
      guard extras.isEmpty || (network == .mainnet && extras == [.bound(.mainnet)]) else {
        return IOSVaultInventoryObservation(.inconsistent, .unexpectedIdentity)
      }
      return IOSVaultInventoryObservation(.unavailable, .legacyProtection)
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
    guard let synchronizable = value(kSecAttrSynchronizable),
          CFGetTypeID(synchronizable) == CFBooleanGetTypeID(),
          !CFBooleanGetValue(unsafeBitCast(synchronizable, to: CFBoolean.self))
    else { return (.synchronizationMismatch, nil) }
    guard equals(
      value(kSecAttrAccessible), kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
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
fileprivate final class IOSNativeVaultBuffer {
  let status: UInt32
  private let lock = NSLock()
  private var allocation: SealMobileBuffer

  init(_ result: SealNativeFinishResult) {
    status = result.status
    allocation = result.response
  }

  init(_ result: SealNativeDisplayResult) {
    status = result.status
    allocation = result.display
  }

  init(_ result: SealRoundDisplayResult) {
    status = result.status
    allocation = result.response_json
  }

  deinit { close() }

  func close() {
    lock.lock()
    let owned = allocation
    allocation = SealMobileBuffer(data: nil, len: 0)
    lock.unlock()
    seal_mobile_free(owned)
  }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard status == 0, let pointer = allocation.data, allocation.len > 0 else { return nil }
    return body(UnsafeBufferPointer(start: pointer, count: allocation.len))
  }

  func publicResult(maximumBytes: Int = 70 * 1024) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard status == 0 else {
      guard allocation.data == nil, allocation.len == 0 else { return .failure(.native) }
      switch status {
      case 3: return .failure(.custodyCorrupt)
      case 5: return .failure(.expired)
      case 11: return .failure(.networkMismatch)
      case 12: return .failure(.adoptionRequired)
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
    case idle, owned(SealNativeToken), transferred, closed
    case uncertain(SealNativeToken?)
  }
  let deadline: TimeInterval
  private let lock = NSLock()
  private let cancel: (SealNativeToken) -> UInt32
  private var state: State = .idle

  init(deadline: TimeInterval, cancel: @escaping (SealNativeToken) -> UInt32 = { seal_native_cancel_handle($0) }) {
    self.deadline = deadline
    self.cancel = cancel
  }

  deinit { _ = close() }

  func beginAdoption() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard case .idle = state else { return false }
    state = .uncertain(nil)
    return true
  }

  func accept(_ result: SealVaultScanResult) -> Result<Void, IOSVaultFailure> {
    lock.lock()
    defer { lock.unlock() }
    guard case .uncertain(nil) = state else { return .failure(.native) }
    let nonzero = withUnsafeBytes(of: result.handle.bytes) { $0.contains { $0 != 0 } }
    if result.status == 0, nonzero {
      state = .owned(result.handle)
      return .success(())
    }
    if [UInt32(1), 4, 9, 11, 12, 14, 15].contains(result.status), !nonzero {
      state = .closed
      switch result.status {
      case 11: return .failure(.networkMismatch)
      case 12: return .failure(.adoptionRequired)
      case 14, 15: return .failure(.unavailable)
      default: return .failure(.native)
      }
    }
    state = .uncertain(nonzero ? result.handle : nil)
    return .failure(.storage)
  }

  func copyHandle() -> SealNativeToken? {
    lock.lock()
    defer { lock.unlock() }
    if case .owned(let handle) = state { return handle }
    return nil
  }

  fileprivate func transfer(matching expected: SealNativeToken) -> Bool {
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
  /// Terminal: the bound record is committed and legacy custody retired.
  case adopted
  /// Internal adoption phases; never delivered to a caller. `adoptionPrepared`
  /// ends the read-only preflight; `adoptionConsented` only names the phase a
  /// redeemed native consent starts and is never produced as a result.
  case adoptionPrepared, adoptionConsented, adoptionRead, adoptionVerified
  case inventory(IOSVaultInventoryObservation)
  case display(IOSVaultDisplayBuffer)
  case reviewScan(IOSVaultScanHandleOwner)
  case address(IOSAddressVerificationResult)
  case phrase(IOSPhraseWords)
  case sharedSpendReview(IOSSharedSpendReview)
  case sharedSpendResponse(SealNativeToken, IOSSharedSpendCanonicalResponse)
  case signingRoundReview(IOSSigningRoundReview)
  case signingRoundResponse(SealRoundResponseHandle, UInt32)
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
    if case .signingRoundReview(let review) = self { review.close() }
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
    let output = input.withUnsafeBufferPointer { seal_mobile_call($0.baseAddress, $0.count) }
    defer { seal_mobile_free(output) }
    guard let pointer = output.data, output.len > 0, output.len <= 128,
          let object = try? JSONSerialization.jsonObject(with: Data(bytes: pointer, count: output.len)),
          let dictionary = object as? [String: Any], dictionary.count == 1 else { return false }
    return dictionary["ok"] as? Bool == true
  }
}

private final class IOSSigningLeaseOwner {
  private let lock = NSLock()
  private var token: SealNativeToken
  private var closed = false
  init(_ token: inout SealNativeToken) {
    self.token = token
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
  func withToken<T>(_ body: (SealNativeToken) -> T) -> T? {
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
  deinit { close() }
}

enum IOSAccountExportKind: UInt32 {
  case account = 1
  case texAccountExtension = 6
  case pairingContext = 9
}

/// Owns one selected-context export lease from consent until the rendered QR
/// is retired. Cancellation during a native finish suppresses publication;
/// the serial worker performs the final close after that finish returns.
private final class IOSAccountExportOwner {
  private enum Phase: Equatable { case owned, finishing, consumed, closing, closed }
  private let lock = NSLock()
  private let cancelNative: (SealNativeToken) -> UInt32
  let id: String
  let kind: IOSAccountExportKind
  let deadline: TimeInterval
  private var token: SealNativeToken
  private var phase = Phase.owned
  private var cancelRequested = false
  private var releaseVerified = true

  init(id: String, kind: IOSAccountExportKind, deadline: TimeInterval,
       token: inout SealNativeToken, cancel: @escaping (SealNativeToken) -> UInt32) {
    self.id = id
    self.kind = kind
    self.deadline = deadline
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  /// Returns the native result and whether the exact owner still permits it
  /// to be rendered. The borrowed token is erased before returning.
  func finish<T>(_ body: (SealNativeToken) -> T) -> (result: T, publish: Bool)? {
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
  case signingRoundReview(SealNativeToken)
  case signingRoundFinish(IOSSigningRoundLeaseOwner)
  case exportAccount(IOSAccountExportOwner)
  case reviewScan(IOSVaultScanHandleOwner, IOSVaultReviewProfile)
  case addressVerify(IOSAddressVerificationInput)
  case phrase(IOSPhraseOwner)
  case viewingInstall(IOSViewingInstallOwner)
  case passphrase(IOSPassphraseContextOwner)
}

final class IOSViewingInstallOwner {
  private let lock = NSLock()
  private let cancelNative: (SealNativeToken) -> UInt32
  private var token: SealNativeToken
  private var closed = false

  init(_ token: inout SealNativeToken, cancel: @escaping (SealNativeToken) -> UInt32) {
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  func withToken<T>(_ body: (SealNativeToken) -> T) -> T? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }

  private func takeToken() -> SealNativeToken? {
    lock.lock()
    guard !closed else { lock.unlock(); return nil }
    let owned = token
    closed = true
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    return owned
  }

  func commit(_ body: (SealNativeToken) -> UInt32) -> Bool {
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

/// The exact Rust adoption owner and its native-only 80-byte staged record.
/// The record never becomes Swift `Data`, a Dart value or a generic getter.
private final class IOSAdoptionOwner {
  enum Path { case adopt, reconcile }
  let id: String
  private let lock = NSLock()
  private let recordLock = NSLock()
  private var handle: SealNativeToken
  private var closed = false
  private let record = UnsafeMutablePointer<UInt8>.allocate(capacity: IOSVaultQueries.payloadBytes)
  private var recordReady = false
  /// Set inside the storage commit; a later cancellation reports this outcome.
  private(set) var committed: Result<Void, IOSVaultFailure>?
  private(set) var path: Path = .adopt
  /// Set while a bound item may exist that is not yet authoritative.
  private(set) var staged = false
  /// True only when this owner created the staged item and may roll it back.
  private(set) var ownsStaged = false

  init(id: String, handle: inout SealNativeToken) {
    self.id = id
    self.handle = handle
    record.initialize(repeating: 0, count: IOSVaultQueries.payloadBytes)
    withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  deinit {
    eraseRecord()
    record.deallocate()
    withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  func select(_ path: Path) { lock.lock(); self.path = path; lock.unlock() }
  func markStaged(_ value: Bool, owned: Bool = false) {
    lock.lock(); staged = value; ownsStaged = value && owned; lock.unlock()
  }
  func markCommitted(_ outcome: Result<Void, IOSVaultFailure>) { lock.lock(); committed = outcome; lock.unlock() }

  func withHandle<T>(_ body: (SealNativeToken) -> T) -> T? {
    lock.lock()
    if closed { lock.unlock(); return nil }
    var borrowed = handle
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }

  /// Rust writes only after its exact owner commits; the output is zeroed first.
  /// Cancellation does not wait for this call: Rust then publishes nothing.
  func adopt(_ sessions: IOSVaultNativeSessions, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    recordLock.lock(); defer { recordLock.unlock() }
    let output = UnsafeMutableBufferPointer(start: record, count: IOSVaultQueries.payloadBytes)
    let status = withHandle { sessions.adopt($0, protected, output) } ?? 2
    recordReady = status == 0
    if !recordReady { _ = memset_s(record, IOSVaultQueries.payloadBytes, 0, IOSVaultQueries.payloadBytes) }
    return status
  }

  func withRecord<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    recordLock.lock(); defer { recordLock.unlock() }
    guard recordReady, withHandle({ _ in true }) == true else { return nil }
    return body(UnsafeBufferPointer(start: record, count: IOSVaultQueries.payloadBytes))
  }

  func eraseRecord() {
    recordLock.lock()
    _ = memset_s(record, IOSVaultQueries.payloadBytes, 0, IOSVaultQueries.payloadBytes)
    recordReady = false
    recordLock.unlock()
  }

  /// Exact Rust retirement (status 0, 2 or 5). The record is erased separately
  /// on the serial worker so lifecycle cancellation never waits on derivation.
  func cancel(_ sessions: IOSVaultNativeSessions) -> Bool {
    guard let released = withHandle({ [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) }) else { return true }
    if released { lock.lock(); closed = true; lock.unlock() }
    return released
  }
}

/// Native disclosure selected by the read-only metadata preflight.
enum IOSAdoptionDisclosure: Equatable {
  /// The legacy testnet-format record would be rewritten for this mainnet build.
  case useOnMainnet
  /// Adoption already committed; only the older legacy item remains to retire.
  /// No network change is pending.
  case finishUpdate
}

/// One-use native consent evidence for exactly one adoption owner. Minted only
/// after the read-only preflight, handed to the native sheet and never to a
/// channel. Redemption requires the same id, Rust adoption owner, lifetime
/// ticket and an unexpired deadline; owner retirement revokes it.
final class IOSAdoptionConsent {
  private enum State { case issued, consumed, revoked }
  let id: String
  let disclosure: IOSAdoptionDisclosure
  let deadline: TimeInterval
  fileprivate weak var owner: IOSAdoptionOwner?
  fileprivate let ticket: IOSVaultLifetime.Ticket
  private var state = State.issued

  fileprivate init(owner: IOSAdoptionOwner, disclosure: IOSAdoptionDisclosure, ticket: IOSVaultLifetime.Ticket) {
    id = owner.id; self.owner = owner; self.disclosure = disclosure
    self.ticket = ticket; deadline = ticket.deadline
  }

  var isIssued: Bool { precondition(Thread.isMainThread); return state == .issued }

  fileprivate func revoke() {
    precondition(Thread.isMainThread)
    if state == .issued { state = .revoked }
  }

  /// Consumes the evidence once. Any mismatch or expiry revokes it instead.
  fileprivate func redeem(owner: IOSAdoptionOwner, ticket: IOSVaultLifetime.Ticket, now: TimeInterval) -> Bool {
    precondition(Thread.isMainThread)
    guard state == .issued else { return false }
    guard self.owner === owner, owner.id == id, self.ticket == ticket, now < deadline,
          owner.withHandle({ _ in true }) == true else { state = .revoked; return false }
    state = .consumed
    return true
  }
}

/// Only purpose-specific operations can use a protected item. No plaintext getter.
private final class IOSVaultStore {
  private let keychain: IOSVaultKeychain
  private let sessions: IOSVaultNativeSessions
  private let expectations: IOSVaultExpectations
  let network: IOSVaultNetwork

  init() {
    keychain = IOSSystemVaultKeychain(); sessions = IOSDirectVaultSessions()
    expectations = IOSFileVaultExpectations.forApp()
    network = .selected
  }

  #if DEBUG
  init(testKeychain: IOSVaultKeychain, sessions: IOSVaultNativeSessions, expectations: IOSVaultExpectations,
       network: IOSVaultNetwork) {
    keychain = testKeychain; self.sessions = sessions
    self.expectations = expectations
    self.network = network
  }
  #endif

  /// D1 deliberately provides no path that reads or rewrites deployed
  /// user-presence custody. Keep this guard at every legacy helper boundary;
  /// UI eligibility and today's call graph are not security boundaries.
  var legacyPolicyFailure: IOSVaultFailure? { .unavailable }

  func removeConfirmed() -> Result<Void, IOSVaultFailure> {
    IOSVaultRemoval.perform(keychain: keychain, expectations: expectations)
  }

  func inspectProtectedMetadata(context: LAContext) -> Result<IOSVaultInventoryObservation, IOSVaultFailure> {
    IOSVaultInventory.observeAuthenticated(keychain: keychain, expectations: expectations, context: context,
                                           network: network)
  }

  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval {
    try IOSVaultStorage.withLock { try expectations.prepareRemoval() }
  }

  func removeConfirmed(prepared: IOSPreparedVaultExpectationRemoval) throws {
    try IOSVaultRemoval.mutateHeld(keychain: keychain, prepared: prepared)
  }

  /// Resumes only a creation transaction proven by the exact durable journal.
  /// Keychain presence may be interaction-required here; normal inventory still
  /// performs its fresh metadata inspection before custody can be used.
  func reconcilePendingCreation() throws {
    try IOSVaultStorage.withLock {
      guard let pending = try expectations.recoverCreationJournal() else { return }
      guard pending.network == network else { throw IOSVaultFailure.storage }
      let form = try expectations.readForm()
      let identities = try IOSVaultQueries.presentIdentities(keychain)
      let expected = IOSVaultIdentity.bound(network)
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
          guard try expectations.readForm() == .bound(network, adopted: false) else {
            throw IOSVaultFailure.storage
          }
          try expectations.deleteCreation(pending)
        case (.some(let currentForm), let present)
          where currentForm == .bound(network, adopted: false) && present == [expected]:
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
    // Any recognised marker or fixed app-owned Keychain identity, including an
    // interrupted commit from another build network, is occupied.
    do {
      guard try expectations.readForm() == nil,
            try expectations.recoverCreationJournal() == nil,
            try IOSVaultQueries.presentIdentities(keychain).isEmpty
      else { return .failure(.alreadyExists) }
    } catch let failure as IOSVaultFailure { return .failure(failure) }
    catch { return .failure(.unavailable) }
    guard buffer.status == 0 else { return .failure(buffer.status == 5 ? .expired : .native) }
    return autoreleasepool {
      buffer.withBytes { bytes -> Result<IOSVaultReadResult, IOSVaultFailure> in
        guard bytes.count == IOSVaultQueries.payloadBytes,
              seal_vault_validate(bytes.baseAddress, bytes.count) == 0,
              sessions.networkStatus(bytes) == 0,
              let value = CFDataCreateWithBytesNoCopy(
                nil, bytes.baseAddress, bytes.count, kCFAllocatorNull
              ) else { return .failure(.corrupt) }
        let context = LAContext()
        context.interactionNotAllowed = true
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        // Fresh custody always uses the identity bound to this build network.
        guard let query = IOSVaultQueries.addition(value, context: context, identity: .bound(network)) else {
          return .failure(.unavailable)
        }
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
        let viewingPreparedStatus = viewing.withToken {
          sessions.viewingInstallPrepare(
            $0, UnsafeBufferPointer(start: bytes.baseAddress, count: bytes.count))
        }
        guard viewingPreparedStatus == 0 else { return .failure(.storage) }
        return .success(.creationViewingPrepared(viewing))
      } ?? .failure(.native)
    }
  }

  // MARK: Bounded adoption. Mutations run under the storage lock with a
  // noninteractive context; authentication never runs under either lock.

  /// Read-only. Selects adoption of the legacy record or reconciliation of a
  /// committed adoption whose legacy item remains.
  func adoptionPreflight() -> Result<IOSAdoptionOwner.Path, IOSVaultFailure> {
    // Deployed user-presence custody is intentionally never rewritten into the
    // passcode-only form. The user handles recovery or removal explicitly.
    .failure(legacyPolicyFailure ?? .unavailable)
  }

  private func requireForm(_ expected: IOSVaultExpectationForm) -> Bool {
    (try? IOSVaultStorage.withLock { try expectations.readForm() }) == expected
  }

  private static func status(_ status: OSStatus) -> IOSVaultFailure {
    IOSVaultFailure.keychain(status).custodyReadFailure
  }

  /// One fresh protected read: the legacy record to adopt, or the committed
  /// bound record whose proof precedes legacy retirement.
  func adoptionRead(_ owner: IOSAdoptionOwner, context: LAContext, isCurrent: () -> Bool,
                    beginRead: () -> Bool, endRead: () -> Void) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    if let failure = legacyPolicyFailure { return .failure(failure) }
    let adopting = owner.path == .adopt
    let identity: IOSVaultIdentity = adopting ? .legacy : .bound(network)
    let form: IOSVaultExpectationForm = adopting ? .legacy : .bound(network, adopted: true)
    return autoreleasepool {
      guard beginRead() else { return .failure(.cancelled) }
      let (status, object) = keychain.copy(IOSVaultQueries.retrieval(context: context, identity: identity))
      endRead()
      guard status == errSecSuccess else { return .failure(Self.status(status)) }
      guard isCurrent() else { return .failure(.cancelled) }
      guard requireForm(form) else { return .failure(.custodyCorrupt) }
      guard let object, CFGetTypeID(object) == CFDataGetTypeID() else { return .failure(.custodyCorrupt) }
      let value = unsafeBitCast(object, to: CFData.self)
      guard CFDataGetLength(value) == IOSVaultQueries.payloadBytes,
            let pointer = CFDataGetBytePtr(value) else { return .failure(.custodyCorrupt) }
      switch seal_vault_validate(pointer, IOSVaultQueries.payloadBytes) {
      case 0: break
      case 1: return .failure(.custodyCorrupt)
      default: return .failure(.native)
      }
      guard isCurrent() else { return .failure(.cancelled) }
      let protected = UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)
      if !adopting {
        switch sessions.networkStatus(protected) {
        case 0: return .success(.adoptionVerified)
        case 11: return .failure(.networkMismatch)
        case 12: return .failure(.adoptionRequired)
        default: return .failure(.custodyCorrupt)
        }
      }
      switch owner.adopt(sessions, protected) {
      case 0: return isCurrent() ? .success(.adoptionRead) : .failure(.cancelled)
      case 11: return .failure(.networkMismatch)
      case 5: return .failure(.expired)
      case 2: return .failure(.cancelled)
      default: return .failure(.native)
      }
    }
  }

  /// Removes only a staged bound item created by this exact adoption owner.
  private func removeStagedLocked() throws {
    guard try expectations.readForm() == .legacy else { throw IOSVaultFailure.storage }
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    let status = keychain.delete(IOSVaultQueries.removal(context: context, identity: .bound(network)))
    guard status == errSecSuccess || status == errSecItemNotFound,
          try !IOSVaultQueries.exists(keychain, .bound(network)) else { throw IOSVaultFailure.storage }
  }

  /// Adds the bound item beside the untouched legacy item. Not a commit point.
  func stageAdoption(_ owner: IOSAdoptionOwner) -> Result<Void, IOSVaultFailure> {
    if let failure = legacyPolicyFailure { return .failure(failure) }
    return IOSVaultStorage.withLock { () -> Result<Void, IOSVaultFailure> in
      defer { owner.eraseRecord() }
      do {
        guard try expectations.readForm() == .legacy, try IOSVaultQueries.exists(keychain, .legacy)
        else { return .failure(.storage) }
        // A prior interrupted attempt may have already published the bound
        // item. Preserve it and let the fresh authenticated readback prove it
        // is the exact record computed by this owner.
        if try IOSVaultQueries.exists(keychain, .bound(network)) {
          owner.markStaged(true, owned: false)
          return .success(())
        }
        let status = owner.withRecord { bytes -> OSStatus in
          guard let value = CFDataCreateWithBytesNoCopy(nil, bytes.baseAddress, bytes.count, kCFAllocatorNull)
          else { return errSecAllocate }
          let context = LAContext()
          context.interactionNotAllowed = true
          context.touchIDAuthenticationAllowableReuseDuration = 0
          defer { context.invalidate() }
          guard let query = IOSVaultQueries.addition(value, context: context, identity: .bound(network))
          else { return errSecParam }
          return keychain.add(query)
        } ?? errSecParam
        // Only a successful add proves that this owner created the item. A
        // duplicate or uncertain failure may describe an item created by an
        // earlier attempt, so preserve it for authenticated equality checking.
        guard status == errSecSuccess else { return .failure(.storage) }
        owner.markStaged(true, owned: true)
        return .success(())
      } catch { return .failure(.storage) }
    }
  }

  /// Protected readback of the staged item with the same operation context.
  /// Rust accepts only the exact computed record for this build network.
  func verifyStaged(_ owner: IOSAdoptionOwner, context: LAContext, isCurrent: () -> Bool,
                    beginRead: () -> Bool, endRead: () -> Void) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    if let failure = legacyPolicyFailure { return .failure(failure) }
    return autoreleasepool { () -> Result<IOSVaultReadResult, IOSVaultFailure> in
      guard beginRead() else { return .failure(.cancelled) }
      let (status, object) = keychain.copy(IOSVaultQueries.retrieval(context: context, identity: .bound(network)))
      endRead()
      guard status == errSecSuccess else {
        let failure = Self.status(status)
        return .failure([.cancelled, .denied].contains(failure) ? failure : .storage)
      }
      guard isCurrent() else { return .failure(.cancelled) }
      guard requireForm(.legacy), let object, CFGetTypeID(object) == CFDataGetTypeID() else { return .failure(.storage) }
      let value = unsafeBitCast(object, to: CFData.self)
      guard CFDataGetLength(value) == IOSVaultQueries.payloadBytes, let pointer = CFDataGetBytePtr(value)
      else { return .failure(.storage) }
      let verified = owner.withHandle {
        sessions.verifyAdoption($0, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
      }
      switch verified {
      case 0?: return isCurrent() ? .success(.adoptionVerified) : .failure(.cancelled)
      case 5?: return .failure(.expired)
      case 2?, nil: return .failure(.cancelled)
      default: return .failure(.storage)
      }
    }
  }

  /// Commit point for adoption (marker swap), then legacy retirement. For a
  /// reconciliation the bound record was just proven; only retirement runs.
  func commitAdoption(_ owner: IOSAdoptionOwner) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    if let failure = legacyPolicyFailure { return .failure(failure) }
    return IOSVaultStorage.withLock { () -> Result<IOSVaultReadResult, IOSVaultFailure> in
      switch owner.path {
      case .adopt:
        guard owner.staged, (try? expectations.readForm()) == .legacy,
              (try? IOSVaultQueries.exists(keychain, .legacy)) == true,
              (try? IOSVaultQueries.exists(keychain, .bound(network))) == true else { return .failure(.storage) }
        do { try expectations.commitAdoption() }
        catch IOSVaultFailure.adoptionUncertain {
          owner.markStaged(false)
          owner.markCommitted(.failure(.adoptionUncertain))
          return .failure(.adoptionUncertain)
        } catch { return .failure(.storage) }
        owner.markStaged(false)
      case .reconcile:
        guard (try? expectations.readForm()) == .bound(network, adopted: true) else { return .failure(.storage) }
      }
      let outcome = retireLegacyLocked()
      owner.markCommitted(outcome)
      return outcome.map { .adopted }
    }
  }

  private func retireLegacyLocked() -> Result<Void, IOSVaultFailure> {
    guard (try? expectations.readForm()) == .bound(network, adopted: true) else { return .failure(.adoptionIncomplete) }
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    let status = keychain.delete(IOSVaultQueries.removal(context: context, identity: .legacy))
    guard status == errSecSuccess || status == errSecItemNotFound,
          (try? IOSVaultQueries.exists(keychain, .legacy)) == false else { return .failure(.adoptionIncomplete) }
    return .success(())
  }

  /// Precommit cleanup after cancellation or failure. Leaves the legacy
  /// record untouched and never removes a staged item this owner did not create.
  func rollbackStaged(_ owner: IOSAdoptionOwner) {
    owner.eraseRecord()
    guard owner.staged, owner.ownsStaged, owner.committed == nil else { return }
    IOSVaultStorage.withLock { if (try? removeStagedLocked()) != nil { owner.markStaged(false) } }
  }

  // The caller owns a fresh context, cancellation and the exact operation lifetime.
  // SecItemCopyMatching may block for authentication; never call under a gate lock.
  func useProtected(
    context: LAContext,
    intent: IOSVaultReadIntent,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool,
    beginRead: () -> Bool,
    endRead: () -> Void,
    now: @escaping () -> TimeInterval
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    defer { context.invalidate() }
    guard isCurrent() else { return .failure(.cancelled) }
    switch intent {
    case .sharedSpendReview, .signingRoundReview, .reviewScan, .addressVerify:
      // Review and address facts use the process viewing context and can never
      // fall through to a protected custody read.
      return .failure(.native)
    default: break
    }
    let phrase: Bool
    if case .phrase = intent { phrase = true } else { phrase = false }
    let form: IOSVaultExpectationForm
    let identity: IOSVaultIdentity
    let expectedIdentities: Set<IOSVaultIdentity>
    do {
      let observed = try IOSVaultStorage.withLock { try expectations.readForm() }
      guard let observed else { return .failure(.custodyMissing) }
      form = observed
      switch (observed, phrase) {
      case (.bound(let bound, _), true): identity = .bound(bound)
      case (.bound(network, _), false): identity = .bound(network)
      default:
        _ = try IOSVaultExpectationBinding.present(observed, network: network)
        return .failure(.networkMismatch)
      }
      expectedIdentities = [identity]
      let present = try IOSVaultStorage.withLock { try IOSVaultQueries.presentIdentities(keychain) }
      if case .bound(network, adopted: true) = observed,
         present == [identity, .legacy] {
        return .failure(.adoptionIncomplete)
      }
      guard present == expectedIdentities else {
        return .failure(.custodyCorrupt)
      }
    } catch let failure as IOSVaultFailure { return .failure(failure.custodyReadFailure) }
    catch { return .failure(.unavailable) }
    return autoreleasepool {
      guard beginRead() else { return .failure(.cancelled) }
      let (status, object) = keychain.copy(IOSVaultQueries.retrieval(context: context, identity: identity))
      endRead()
      guard status == errSecSuccess else { return .failure(IOSVaultFailure.keychain(status).custodyReadFailure) }
      guard isCurrent() else { return .failure(.cancelled) }
      do {
        guard try IOSVaultStorage.withLock({
          let currentForm = try expectations.readForm()
          let currentIdentities = try IOSVaultQueries.presentIdentities(keychain)
          return currentForm == form && currentIdentities == expectedIdentities
        }) else { return .failure(.custodyCorrupt) }
      } catch let failure as IOSVaultFailure { return .failure(failure.custodyReadFailure) }
      catch { return .failure(.unavailable) }
      guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else {
        return .failure(.custodyCorrupt)
      }
      let protectedResult = unsafeBitCast(object, to: CFDictionary.self)
      let validated = IOSVaultInventory.validateAttributes(
        protectedResult, identity: identity, requireData: true)
      guard validated.failure == nil, let value = validated.data else {
        return .failure(.custodyCorrupt)
      }
      // The returned dictionary retains this OS-managed CFData. Borrow it
      // without bridging the secret into Swift Data; Rust clears its own copy
      // before this autorelease scope and the fresh LAContext are released.
      guard CFDataGetLength(value) == IOSVaultQueries.payloadBytes,
            let pointer = CFDataGetBytePtr(value) else { return .failure(.custodyCorrupt) }
      // Validate the authenticated record before any purpose-specific primitive.
      // Generic native status codes after this point cannot prove key corruption.
      switch seal_vault_validate(pointer, IOSVaultQueries.payloadBytes) {
      case 0: break
      case 1: return .failure(.custodyCorrupt)
      default: return .failure(.native)
      }
      // A valid record for another network is typed, never corrupt, and never
      // reaches export, review, address or signing. Phrase viewing is neutral.
      if !phrase {
        switch sessions.networkStatus(UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)) {
        case 0: break
        case 11: return .failure(.networkMismatch)
        case 12: return .failure(.adoptionRequired)
        case 1: return .failure(.custodyCorrupt)
        default: return .failure(.native)
        }
      }
      guard isCurrent() else { return .failure(.cancelled) }
      if case .viewingInstall(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else { return .failure(.cancelled) }
        let status = owner.withToken {
          sessions.viewingInstallPrepare(
            $0, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else { return .failure(.cancelled) }
        switch status {
        case 0?:
          return .success(.viewingPrepared(
            owner, IOSVaultInventoryObservation(.locked, recoveryEligible: true)))
        case 2?: return .failure(.cancelled)
        case 5?: return .failure(.expired)
        case 11?: return .failure(.networkMismatch)
        case 14?, 15?: return .failure(.unavailable)
        default: return .failure(.native)
        }
      }
      if case .passphrase(let owner) = intent {
        guard admission.isCurrent(admissionTicket), isCurrent(), now() < owner.deadline else {
          return .failure(.cancelled)
        }
        let status = owner.prepare {
          sessions.preparePassphraseContext(
            $0, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }
        guard admission.isCurrent(admissionTicket), isCurrent(), now() < owner.deadline else {
          return .failure(.cancelled)
        }
        switch status {
        case 0?: return .success(.passphrasePrepared(owner))
        case 2?: return .failure(.cancelled)
        case 3?: return .failure(.custodyCorrupt)
        case 5?: return .failure(.expired)
        case 7?, 14?, 15?: return .failure(.unavailable)
        case 11?: return .failure(.networkMismatch)
        case 12?: return .failure(.adoptionRequired)
        default: return .failure(.native)
        }
      }
      if case .sharedSpendReview(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else { return .failure(.cancelled) }
        let reviewed: Result<IOSVaultReadResult, IOSVaultFailure>? = owner.withToken { token in
          let profile = sessions.requestProfile(token)
          if profile == 3 {
            let buffer = IOSNativeVaultBuffer(sessions.reviewTransparentOperation(token))
            guard buffer.status == 0 else {
              guard buffer.withBytes({ _ in true }) == nil else { return .failure(.storage) }
              switch buffer.status {
              case 2: return .failure(.cancelled)
              case 5: return .failure(.expired)
              case 7: return .failure(.unavailable)
              case 11: return .failure(.networkMismatch)
              case 12: return .failure(.adoptionRequired)
              default: return .failure(.native)
              }
            }
            guard let review = buffer.withBytes({ IOSSharedSpendReview(transparentOperationBytes: $0) }) ?? nil,
                  review.binding.handleHex() == IOSSharedSpendBinding.hex(token),
                  isCurrent(), admission.isCurrent(admissionTicket), owner.transfer()
            else { return .failure(.cancelled) }
            return .success(.sharedSpendReview(review))
          }
          if profile == 2 {
            let buffer = IOSNativeVaultBuffer(sessions.reviewLinkedTex(token))
            guard buffer.status == 0 else {
              guard buffer.withBytes({ _ in true }) == nil else { return .failure(.storage) }
              switch buffer.status {
              case 2: return .failure(.cancelled)
              case 5: return .failure(.expired)
              case 7: return .failure(.unavailable)
              case 11: return .failure(.networkMismatch)
              case 12: return .failure(.adoptionRequired)
              default: return .failure(.native)
              }
            }
            guard let review = buffer.withBytes({ IOSSharedSpendReview(linkedTexBytes: $0) }) ?? nil,
                  review.binding.handleHex() == IOSSharedSpendBinding.hex(token),
                  isCurrent(), admission.isCurrent(admissionTicket), owner.transfer()
            else { return .failure(.cancelled) }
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
            case 12: return .failure(.adoptionRequired)
            default: return .failure(.native)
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
            maximumBytes: owner.profile == .transparentOperationV1 ? 8 * 1024 : 64 * 1024
          )
          guard response.status == 0, response.withBytes({ !$0.isEmpty }) == true,
                isCurrent(), admission.isCurrent(admissionTicket),
                let transferred = owner.transfer()
          else {
            switch response.status {
            case 3: return .failure(.custodyCorrupt)
            case 5: return .failure(.expired)
            case 11: return .failure(.networkMismatch)
            case 12: return .failure(.adoptionRequired)
            default: return .failure(.native)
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
        guard admission.isCurrent(admissionTicket) else { return .failure(.cancelled) }
        let finished: Result<IOSVaultReadResult, IOSVaultFailure>? = owner.withToken { lease in
          let protected = UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)
          let native = sessions.finishRound(lease, protected)
          guard native.status == 0, IOSSigningRoundCoordinator.validResponse(native.response),
                native.remaining_ms > 0, isCurrent(), admission.isCurrent(admissionTicket)
          else {
            switch native.status {
            case 3: return .failure(.custodyCorrupt)
            case 5: return .failure(.expired)
            case 11: return .failure(.networkMismatch)
            case 12: return .failure(.adoptionRequired)
            default: return .failure(.native)
            }
          }
          owner.close()
          return .success(.signingRoundResponse(native.response, native.remaining_ms))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          return .failure(.cancelled)
        }
        return finished ?? .failure(.cancelled)
      }
      let result: SealNativeFinishResult
      switch intent {
      case .sign(let lease):
        guard let finished = lease.withToken({ token -> SealNativeFinishResult in
          guard seal_native_status(token) == 0 else {
            return SealNativeFinishResult(status: 5, response: SealMobileBuffer(data: nil, len: 0))
          }
          return sessions.finish(token, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }) else { return .failure(.cancelled) }
        result = finished
      case .exportAccount(let owner):
        guard let finished = owner.finish({ token in
          sessions.finishAccountExport(
            token, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)
          )
        }) else { return .failure(.cancelled) }
        let pairing = IOSNativeVaultBuffer(finished.result)
        defer { pairing.close() }
        guard finished.publish else { return .failure(.cancelled) }
        guard pairing.status == 0 else { return pairing.publicResult() }
        let rendered: Result<IOSVaultReadResult, IOSVaultFailure>? = pairing.withBytes { bytes in
          guard isCurrent(), now() < owner.deadline else { return .failure(.cancelled) }
          let display = IOSNativeVaultBuffer(sessions.renderPairingContext(bytes))
          guard isCurrent(), now() < owner.deadline else {
            display.close(); return .failure(.cancelled)
          }
          return display.publicResult(maximumBytes: 96 * 1024)
        }
        return rendered ?? .failure(.native)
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
        guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
        let revealed = owner.withHandle { token in
          IOSPhraseWords.reveal(deadline: owner.deadline, now: now) { output in
            sessions.revealPhrase(token, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes), output)
          }
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let words)? = revealed { words.close() }
          return .failure(.cancelled)
        }
        return revealed?.map { .phrase($0) } ?? .failure(.cancelled)
      case .addressVerify(let input):
        // The exact Rust address claim rejects a stale owner. Do not hold the
        // admission mutex through derivation or block main-thread cancellation.
        guard admission.isCurrent(admissionTicket), isCurrent() else { return .failure(.cancelled) }
        let verified: Result<IOSVaultReadResult, IOSVaultFailure>? = input.withInputs { token, candidate in
          var value = seal_vault_verify_address(token, candidate.baseAddress, candidate.count)
          defer { withUnsafeMutableBytes(of: &value) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
          return IOSAddressVerificationResult.accept(&value, expected: candidate).map { .address($0) }
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let result)? = verified { result.closePresentation() }
          return .failure(.cancelled)
        }
        return verified ?? .failure(.cancelled)
      case .sharedSpendReview, .sharedSpendFinish, .signingRoundReview, .signingRoundFinish,
           .viewingInstall, .passphrase:
        return .failure(.native)
      }
      let buffer = IOSNativeVaultBuffer(result)
      guard isCurrent() else { return .failure(.cancelled) }
      if case .sign = intent { return buffer.publicResult(maximumBytes: 1536) }
      return buffer.publicResult()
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
      if profile == 3 || profile == 2 {
        let native = profile == 3 ? sessions.reviewTransparentOperation(token) : sessions.reviewLinkedTex(token)
        let buffer = IOSNativeVaultBuffer(native)
        guard buffer.status == 0 else {
          guard buffer.withBytes({ _ in true }) == nil else { return .failure(.storage) }
          switch buffer.status {
          case 2: return .failure(.cancelled)
          case 5: return .failure(.expired)
          case 7, 14, 15: return .failure(.unavailable)
          case 11: return .failure(.networkMismatch)
          default: return .failure(.native)
          }
        }
        let parsed = profile == 3
          ? buffer.withBytes({ IOSSharedSpendReview(transparentOperationBytes: $0) })
          : buffer.withBytes({ IOSSharedSpendReview(linkedTexBytes: $0) })
        guard let review = parsed ?? nil,
              review.binding.handleHex() == IOSSharedSpendBinding.hex(token),
              isCurrent(), admission.isCurrent(admissionTicket), owner.transfer()
        else { return .failure(.cancelled) }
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
        default: return .failure(.native)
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
    token: SealNativeToken,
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
      default: return .failure(.native)
      }
    }
    guard IOSSharedSpendBinding.hex(native.review) == IOSSharedSpendBinding.hex(token),
          let review = buffer.withBytes({ IOSSigningRoundReview(bytes: $0, binding: binding) }) ?? nil,
          isCurrent(), admission.isCurrent(admissionTicket)
    else {
      binding.withUnsafeMutableBytes { IOSSharedSpendBinding.erase($0) }
      return .failure(.cancelled)
    }
    return .success(.signingRoundReview(review))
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
      var value = seal_vault_verify_address(token, candidate.baseAddress, candidate.count)
      defer { withUnsafeMutableBytes(of: &value) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      return IOSAddressVerificationResult.accept(&value, expected: candidate).map { .address($0) }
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

/// The only inactive transition allowed to retain intent is an expected protected
/// Keychain read. Background always invalidates it; delivery requires active UI.
final class IOSVaultLifetime {
  struct Ticket: Equatable {
    fileprivate let generation: UInt64
    fileprivate let id: UUID
    let deadline: TimeInterval
  }

  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var active = false
  private var pending: Ticket?
  private var authenticationHandoff = false
  private let now: () -> TimeInterval
  private var cleanupPending = 0
  private var cleanupFault = false
  private var adoptionUncertain = false

  init(now: @escaping () -> TimeInterval = IOSMonotonicClock.now) { self.now = now }

  /// A storage commit whose outcome this process cannot establish blocks every
  /// custody operation until a restart reclassifies the persistent marker.
  func latchAdoptionUncertain() {
    lock.lock()
    adoptionUncertain = true
    lock.unlock()
  }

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
    if adoptionUncertain { return .adoptionUncertain }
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

  func reserve(deadline: TimeInterval = .infinity) -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    guard active, pending == nil, cleanupPending == 0, !cleanupFault, !adoptionUncertain, now() < deadline else { return nil }
    let ticket = Ticket(generation: generation, id: UUID(), deadline: deadline)
    pending = ticket
    authenticationHandoff = false
    return ticket
  }

  func willResignActive() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    active = false
    if let pending, authenticationHandoff, now() < pending.deadline { return true }
    invalidateLocked()
    return false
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
    return now() < ticket.deadline ? nil : .expired
  }

  func beginProtectedRead(_ ticket: Ticket) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return false }
    authenticationHandoff = true
    return true
  }

  func endProtectedRead(_ ticket: Ticket) {
    lock.lock()
    if pending == ticket { authenticationHandoff = false }
    lock.unlock()
  }

  func finishIfActive(_ ticket: Ticket) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard active, currentFailureLocked(ticket) == nil else { return false }
    invalidateLocked()
    return true
  }

  // Only noninteractive storage or ownership commits run under this lock.
  // Authentication and phrase derivation stay outside for immediate cancellation.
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

  private func invalidateLocked() {
    generation &+= 1
    pending = nil
    authenticationHandoff = false
  }
}

private final class IOSVaultAnswers {
  private let lock = NSLock()
  private let pointer: UnsafeMutablePointer<UInt8>
  private let count: Int

  init?(_ source: UnsafeRawBufferPointer) {
    guard source.count == 6, let base = source.baseAddress else { return nil }
    count = source.count
    pointer = .allocate(capacity: count)
    pointer.initialize(from: base.assumingMemoryBound(to: UInt8.self), count: count)
  }

  deinit {
    erase()
    pointer.deallocate()
  }

  func confirm(_ token: SealNativeToken) -> IOSNativeVaultBuffer {
    lock.lock()
    defer {
      _ = memset_s(pointer, count, 0, count)
      lock.unlock()
    }
    return IOSNativeVaultBuffer(seal_vault_confirm(token, pointer, count))
  }

  func erase() {
    lock.lock()
    _ = memset_s(pointer, count, 0, count)
    lock.unlock()
  }
}

protocol IOSVaultNativeSessions {
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func beginAdoption() -> SealAdoptionBeginResult
  func adopt(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32
  func verifyAdoption(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult
  func beginIndependentBatch(_ binding: SealNativeBatchBinding) -> SealNativeLeaseResult
  func beginPhrase() -> SealPhraseBeginResult
  func beginReviewScan(_ profile: IOSVaultReviewProfile) -> SealVaultScanResult
  func viewingInstallBegin() -> SealViewingInstallResult
  func viewingInstallPrepare(_ install: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func viewingInstallCommit(_ install: SealNativeToken) -> UInt32
  func viewingInstallCancel(_ install: SealNativeToken) -> UInt32
  func viewingInvalidate() -> UInt32
  func viewingStatus() -> UInt32
  func revealPhrase(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32
  func finish(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult
  func renderResponse(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult
  func abortDraft(_ token: SealNativeToken) -> UInt32
  func abortSigning(_ lease: SealNativeToken) -> UInt32
  func cancelHandle(_ handle: SealNativeToken) -> UInt32
  func reset() -> Bool
  func reviewSpend(_ handle: SealNativeToken) -> SealSpendReviewResult
  func requestProfile(_ handle: SealNativeToken) -> UInt32
  func reviewLinkedTex(_ handle: SealNativeToken) -> SealNativeFinishResult
  func reviewTransparentOperation(_ handle: SealNativeToken) -> SealNativeFinishResult
  func beginSpend(_ binding: SealSpendBinding) -> SealNativeLeaseResult
  func beginLinkedTex(_ binding: SealNativeLinkedTexBinding) -> SealNativeLeaseResult
  func beginTransparentOperation(_ binding: SealNativeTransparentOperationBinding) -> SealNativeLeaseResult
  func status(_ lease: SealNativeToken) -> UInt32
  func finishSpend(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult
  func renderSpend(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult
  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> SealNativeLeaseResult
  func finishAccountExport(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult
  func cancelAccountExport(_ lease: SealNativeToken) -> UInt32
  func renderPairingContext(_ pairing: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult
  func beginPassphraseContext() -> SealPassphraseContextBeginResult
  func submitPassphraseContext(
    _ context: SealNativeToken, _ first: UnsafeBufferPointer<UInt8>,
    _ confirmation: UnsafeBufferPointer<UInt8>
  ) -> UInt32
  func preparePassphraseContext(_ context: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32
  func commitPassphraseContext(_ context: SealNativeToken) -> UInt32
  func cancelPassphraseContext(_ context: SealNativeToken) -> UInt32
  func beginPassphraseContextClose() -> SealPassphraseContextCloseResult
  func commitPassphraseContextClose(_ close: SealNativeToken) -> UInt32
  func passphraseContextStatus() -> SealPassphraseContextStateResult
  func phaseSpend(_ token: SealNativeToken) -> SealSpendPhaseResult
  func statusSpend(_ lease: SealNativeToken) -> UInt32
  func abortSpend(_ lease: SealNativeToken) -> UInt32
  func reviewRound(_ review: SealNativeToken) -> SealRoundReviewResult
  func approveRound(_ review: SealNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> SealRoundLeaseResult
  func finishRound(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealRoundResponseResult
  func redisplayRound(_ response: SealRoundResponseHandle) -> SealRoundDisplayResult
}

/// Direct adoption ABI for sessions that do not substitute it.
extension IOSVaultNativeSessions {
  func viewingInstallBegin() -> SealViewingInstallResult { seal_viewing_install_begin() }
  func viewingInstallPrepare(_ install: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    seal_vault_viewing_install_prepare(install, protected.baseAddress, protected.count)
  }
  func viewingInstallCommit(_ install: SealNativeToken) -> UInt32 { seal_viewing_install_commit(install) }
  func viewingInstallCancel(_ install: SealNativeToken) -> UInt32 { seal_viewing_install_cancel(install) }
  func viewingInvalidate() -> UInt32 { seal_viewing_invalidate() }
  func viewingStatus() -> UInt32 { seal_viewing_status() }
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    seal_vault_network_status(protected.baseAddress, protected.count)
  }
  func beginAdoption() -> SealAdoptionBeginResult { seal_vault_adoption_begin() }
  func adopt(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    seal_vault_adopt_network(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func verifyAdoption(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    seal_vault_adoption_verify(handle, protected.baseAddress, protected.count)
  }
  func reviewSpend(_ handle: SealNativeToken) -> SealSpendReviewResult {
    seal_vault_spend_review(handle)
  }
  func requestProfile(_ handle: SealNativeToken) -> UInt32 { seal_request_profile(handle) }
  func reviewLinkedTex(_ handle: SealNativeToken) -> SealNativeFinishResult {
    seal_vault_linked_tex_review(handle)
  }
  func reviewTransparentOperation(_ handle: SealNativeToken) -> SealNativeFinishResult {
    seal_vault_transparent_operation_review(handle)
  }
  func beginSpend(_ binding: SealSpendBinding) -> SealNativeLeaseResult { seal_spend_begin(binding) }
  func beginLinkedTex(_ binding: SealNativeLinkedTexBinding) -> SealNativeLeaseResult {
    seal_native_begin_linked_tex(binding)
  }
  func beginTransparentOperation(_ binding: SealNativeTransparentOperationBinding) -> SealNativeLeaseResult {
    seal_native_begin_transparent_operation(binding)
  }
  func status(_ lease: SealNativeToken) -> UInt32 { seal_native_status(lease) }
  func finishSpend(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    seal_vault_spend_finish(lease, protected.baseAddress, protected.count)
  }
  func renderSpend(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    seal_spend_render_response(lease, response.baseAddress, response.count)
  }
  func phaseSpend(_ token: SealNativeToken) -> SealSpendPhaseResult { seal_spend_phase(token) }
  func statusSpend(_ lease: SealNativeToken) -> UInt32 { seal_spend_status(lease) }
  func abortSpend(_ lease: SealNativeToken) -> UInt32 { seal_spend_abort(lease) }
  func reviewRound(_ review: SealNativeToken) -> SealRoundReviewResult {
    seal_vault_round_review(review)
  }
  func approveRound(_ review: SealNativeToken, _ binding: UnsafeBufferPointer<UInt8>) -> SealRoundLeaseResult {
    seal_round_approve(review, binding.baseAddress, binding.count)
  }
  func finishRound(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealRoundResponseResult {
    seal_vault_round_finish(lease, protected.baseAddress, protected.count)
  }
  func redisplayRound(_ response: SealRoundResponseHandle) -> SealRoundDisplayResult {
    seal_round_redisplay(response)
  }
  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> SealNativeLeaseResult {
    seal_vault_export_begin(kind.rawValue, intent.baseAddress, intent.count)
  }
  func finishAccountExport(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    seal_vault_export_finish(lease, protected.baseAddress, protected.count)
  }
  func cancelAccountExport(_ lease: SealNativeToken) -> UInt32 {
    seal_vault_export_cancel(lease)
  }
  func renderPairingContext(_ pairing: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    seal_vault_render_pairing_context(pairing.baseAddress, pairing.count)
  }
  func beginPassphraseContext() -> SealPassphraseContextBeginResult { seal_passphrase_context_begin() }
  func submitPassphraseContext(
    _ context: SealNativeToken, _ first: UnsafeBufferPointer<UInt8>,
    _ confirmation: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    seal_passphrase_context_submit(
      context, first.baseAddress, first.count, confirmation.baseAddress, confirmation.count)
  }
  func preparePassphraseContext(
    _ context: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    seal_vault_passphrase_context_prepare(context, protected.baseAddress, protected.count)
  }
  func commitPassphraseContext(_ context: SealNativeToken) -> UInt32 { seal_passphrase_context_commit(context) }
  func cancelPassphraseContext(_ context: SealNativeToken) -> UInt32 { seal_passphrase_context_cancel(context) }
  func beginPassphraseContextClose() -> SealPassphraseContextCloseResult { seal_passphrase_context_close_begin() }
  func commitPassphraseContextClose(_ close: SealNativeToken) -> UInt32 {
    seal_passphrase_context_close_commit(close)
  }
  func passphraseContextStatus() -> SealPassphraseContextStateResult { seal_passphrase_context_status() }
}

private struct IOSDirectVaultSessions: IOSVaultNativeSessions {
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult { seal_native_begin(binding) }
  func beginIndependentBatch(_ binding: SealNativeBatchBinding) -> SealNativeLeaseResult {
    seal_native_begin_independent_batch(binding)
  }
  func beginPhrase() -> SealPhraseBeginResult { seal_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile) -> SealVaultScanResult {
    switch profile {
    case .ordinary:
      seal_vault_begin_review_scan()
    case .multipleRecipientV1:
      seal_vault_begin_multiple_recipient_review_scan()
    case .independentTransactionBatchV1:
      seal_vault_begin_independent_batch_review_scan()
    }
  }
  func revealPhrase(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    seal_vault_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func finish(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    seal_native_finish(lease, protected.baseAddress, protected.count)
  }
  func renderResponse(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    seal_native_render_response(lease, response.baseAddress, response.count)
  }
  func abortDraft(_ token: SealNativeToken) -> UInt32 { seal_vault_abort(token) }
  func abortSigning(_ lease: SealNativeToken) -> UInt32 { seal_native_abort(lease, 1) }
  func cancelHandle(_ handle: SealNativeToken) -> UInt32 { seal_native_cancel_handle(handle) }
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
  typealias Completion = (Result<IOSVaultDisplayBuffer?, IOSVaultFailure>) -> Void
  typealias ScanCompletion = (Result<IOSVaultScanHandleOwner, IOSVaultFailure>) -> Void
  typealias PhraseCompletion = (Result<IOSPhraseWords, IOSVaultFailure>) -> Void
  typealias AddressCompletion = (Result<IOSAddressVerificationResult, IOSVaultFailure>) -> Void
  typealias SharedSpendReviewCompletion = (Result<IOSSharedSpendReview, IOSVaultFailure>) -> Void
  typealias SharedSpendFinishCompletion = (Result<(SealNativeToken, IOSSharedSpendCanonicalResponse), IOSVaultFailure>) -> Void
  typealias SharedSpendRenderCompletion = (Result<IOSSharedSpendFrames, IOSVaultFailure>) -> Void
  typealias SigningRoundReviewCompletion = (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void
  typealias SigningRoundFinishCompletion = (Result<(SealRoundResponseHandle, UInt32), IOSVaultFailure>) -> Void
  typealias SigningRoundRedisplayCompletion = (Result<(IOSSigningRoundFrames, UInt32), IOSVaultFailure>) -> Void
  private typealias NativeCompletion = (Result<IOSVaultReadResult, IOSVaultFailure>) -> Void

  private enum Intent {
    case create(SealNativeToken, IOSVaultAnswers, IOSViewingInstallOwner)
    case read(IOSVaultReadIntent)
    case inspect
    case adopt(IOSAdoptionOwner)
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
    /// Adoption creates its context only when native consent is redeemed.
    var context: LAContext?
    let custody: Custody
    var completion: NativeCompletion?
    var awaitConsent: ((IOSAdoptionConsent) -> Void)?
    var consent: IOSAdoptionConsent?
    var timer: DispatchWorkItem?
    var ready: Result<IOSVaultReadResult, IOSVaultFailure>?
    var response: IOSVaultReadResult?
    var passphraseAttempt: ((Result<Void, IOSVaultFailure>) -> Void)?
    var delivered = false
    var responseStage = ResponseStage.raw

    init(ticket: IOSVaultLifetime.Ticket, intent: Intent, custody: Custody,
         context: LAContext?, completion: @escaping NativeCompletion) {
      self.ticket = ticket
      self.intent = intent
      self.context = context
      self.custody = custody
      self.completion = completion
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
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var inactiveResetAttempted = false
  private var backgroundCloseAttempted = false
  private var retiringPhraseId: String?
  private var retiringPassphraseId: String?
  private var creationReconciled = false
  private var viewingBootstrap = ViewingBootstrapState.unattempted
  private var passphraseCloseInFlight = false
  private var selectedPassphraseId: String?
  private static let passphraseCloseBudget: TimeInterval = 120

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
  private var beforeReviewDelivery: (() -> Void)?
  private var beforeAddressDelivery: (() -> Void)?
  private var beforeScanTransferDrain: (() -> Void)?
  var beforeAdoptionReadback: (() -> Void)?
  var beforeAdoptionCommit: (() -> Void)?
  var beforeSharedSpendResponseRender: ((UnsafeBufferPointer<UInt8>) -> Void)?

  init(testKeychain: IOSVaultKeychain, testExpectations: IOSVaultExpectations,
       admission: IOSRustAdmission = IOSRustAdmission(),
       storageGate: IOSVaultStorageGate = IOSVaultStorageGate(),
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       sessions: IOSVaultNativeSessions? = nil, beforeCreateCommit: (() -> Void)? = nil,
       beforeReviewDelivery: (() -> Void)? = nil, beforeScanTransferDrain: (() -> Void)? = nil,
       beforeAddressDelivery: (() -> Void)? = nil, network: IOSVaultNetwork = .selected) {
    self.admission = admission
    self.storageGate = storageGate
    self.now = now
    lifetime = IOSVaultLifetime(now: now)
    let nativeSessions = sessions ?? IOSDirectVaultSessions()
    self.sessions = nativeSessions
    self.beforeCreateCommit = beforeCreateCommit
    self.beforeReviewDelivery = beforeReviewDelivery
    self.beforeAddressDelivery = beforeAddressDelivery
    self.beforeScanTransferDrain = beforeScanTransferDrain
    store = IOSVaultStore(testKeychain: testKeychain, sessions: nativeSessions, expectations: testExpectations,
                          network: network)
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

  var isBusy: Bool { lifetime.isBusy || passphraseCloseInFlight }
  var hasCleanupFault: Bool { lifetime.hasCleanupFault || storageGate.hasCleanupFault }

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

  /// Metadata inventory never prompts. A supported stored vault is published
  /// as locked only after this process owns a complete native viewing context.
  func classifyInventory(
    _ observation: IOSVaultInventoryObservation
  ) -> Result<IOSVaultInventoryObservation, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard observation.state == .locked else { return .success(observation) }
    if sessions.viewingStatus() == 0 {
      viewingBootstrap = .ready
      return .success(observation)
    }
    switch viewingBootstrap {
    case .unattempted: return .failure(.authenticationRequired)
    case .retryRequired(let failure): return .failure(failure)
    case .ready, .invalidated: return .failure(.unavailable)
    }
  }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    inactiveResetAttempted = false
    backgroundCloseAttempted = false
    lifetime.didBecomeActive()
    if let operation, let result = operation.ready { deliver(operation, result) }
  }

  @discardableResult
  func willResignActive(allowIdleReset: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    let handoff = lifetime.willResignActive()
    if !handoff {
      cancelAndResetOwner(allowIdleReset: allowIdleReset, closeSelectedContext: false)
    }
    return handoff
  }

  func didEnterBackground(allowIdleReset: Bool = true) {
    precondition(Thread.isMainThread)
    lifetime.didEnterBackground()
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
      retire(operation, failure: .cancelled)
    }
    else { finishInterruption() }
  }

  func cancel(completion: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if let completion { cleanupWaiters.append(completion) }
    if let operation { retire(operation, failure: .cancelled) }
    else { notifyCleanupWaiters() }
  }

  /// A deliberate attributes-only inspection has no Rust or key-use authority.
  func inspectInventory(completion: @escaping (Result<IOSVaultInventoryObservation, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let admissionTicket = admission.ticket()
    worker.async {
      let context = LAContext()
      context.interactionNotAllowed = true
      defer { context.invalidate() }
      let observed = custody.isCurrent && self.admission.isCurrent(admissionTicket)
        ? self.store.inspectProtectedMetadata(context: context) : .failure(.cancelled)
      DispatchQueue.main.async {
        guard custody.isCurrent, self.admission.isCurrent(admissionTicket) else {
          custody.close(released: !self.hasCleanupFault)
          completion(.failure(.cancelled)); return
        }
        guard case .success(let observation) = observed else {
          custody.close(released: !self.hasCleanupFault)
          completion(observed.map { $0 }); return
        }
        guard observation.state == .locked else {
          custody.close(released: !self.hasCleanupFault)
          completion(.success(observation)); return
        }
        let viewingStatus = self.sessions.viewingStatus()
        if viewingStatus == 0 {
          self.viewingBootstrap = .ready
          custody.close(released: !self.hasCleanupFault)
          completion(.success(observation)); return
        }
        if case .invalidated = self.viewingBootstrap {
          custody.close(released: !self.hasCleanupFault)
          completion(.failure(.unavailable)); return
        }
        if case .ready = self.viewingBootstrap {
          self.viewingBootstrap = .invalidated
          custody.close(released: !self.hasCleanupFault)
          completion(.failure(.unavailable)); return
        }
        var (installTicket, begun) = self.admission.transitionWithTicket { ticket in
          (ticket, self.sessions.viewingInstallBegin())
        }
        defer { withUnsafeMutableBytes(of: &begun.install) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let nonzero = withUnsafeBytes(of: begun.install) { $0.contains { $0 != 0 } }
        guard begun.status == 0, nonzero else {
          self.viewingBootstrap = .invalidated
          let expectedUnavailable = !nonzero && (begun.status == 14 || begun.status == 15)
          custody.close(released: expectedUnavailable)
          completion(.failure(begun.status == 14 || begun.status == 15 ? .unavailable : .storage)); return
        }
        let owner = IOSViewingInstallOwner(&begun.install, cancel: self.sessions.viewingInstallCancel)
        guard let ticket = self.lifetime.reserve(deadline: self.now() + 120) else {
          let released = owner.cancel()
          custody.close(released: released)
          completion(.failure(released ? .inactive : .storage)); return
        }
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedReason = "Unlock Vizor Vault."
        let operation = Operation(ticket: ticket, intent: .read(.viewingInstall(owner)), custody: custody,
                                  context: context) { result in
          switch result {
          case .success(.inventory(let observation)): completion(.success(observation))
          case .failure(let failure): completion(.failure(failure))
          case .success: completion(.failure(.storage))
          }
        }
        self.start(operation)
        self.worker.async {
          let result = self.store.useProtected(
            context: context, intent: .viewingInstall(owner), admission: self.admission,
            admissionTicket: installTicket,
            isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent },
            beginRead: { custody.isCurrent && self.lifetime.beginProtectedRead(ticket) },
            endRead: { self.lifetime.endProtectedRead(ticket) }, now: self.now)
          DispatchQueue.main.async {
            guard self.operation === operation else { return }
            operation.ready = result
            self.deliver(operation, result)
          }
        }
      }
    }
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
  func prepareRetirement(_ removal: IOSVaultStorageGate.Removal) throws -> IOSPreparedVaultExpectationRemoval {
    guard removal.belongs(to: storageGate) else { throw IOSVaultFailure.storage }
    try removal.requireUncommitted()
    let cleared = admission.transition {
      (try? removal.requireUncommitted()) != nil && sessions.reset()
    }
    guard cleared else { removal.block(); throw IOSVaultFailure.storage }
    try removal.requireUncommitted()
    return try store.prepareRemoval()
  }

  func performRetirement(_ removal: IOSVaultStorageGate.Removal,
                         prepared: IOSPreparedVaultExpectationRemoval) throws {
    guard removal.belongs(to: storageGate) else { throw IOSVaultFailure.storage }
    try removal.commit { try store.removeConfirmed(prepared: prepared) }
    guard admission.transition({ sessions.viewingInvalidate() == 0 }) else {
      viewingBootstrap = .invalidated
      throw IOSVaultFailure.storage
    }
    viewingBootstrap = .unattempted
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
          released = self.admission.transition { self.sessions.viewingInvalidate() == 0 }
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

  @discardableResult
  func createConfirmedDraft(token: SealNativeToken, answers source: UnsafeRawBufferPointer,
                            deadline: TimeInterval, completion: @escaping Completion) -> Bool {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return false }
    guard deadline.isFinite, deadline > now(), deadline - now() <= 300 else {
      completion(.failure(.expired)); return false
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return false }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    guard let answers = IOSVaultAnswers(source) else { completion(.failure(.corrupt)); return false }
    let accepted: Operation? = admission.transition {
      guard let ticket = lifetime.reserve(deadline: deadline) else { return nil }
      var begun = sessions.viewingInstallBegin()
      defer { withUnsafeMutableBytes(of: &begun.install) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begun.install) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else { lifetime.cancel(ticket); return nil }
      let viewing = IOSViewingInstallOwner(&begun.install, cancel: sessions.viewingInstallCancel)
      let operation = Operation(ticket: ticket, intent: .create(token, answers, viewing), custody: custody, context: nil,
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

  /// Bounded adoption of the deployed testnet-encoded record by this mainnet
  /// build, or reconciliation of a committed adoption with legacy residue.
  /// Flutter supplies only an exact id. This reserves the exact owners and runs
  /// a read-only metadata preflight, then hands one-use consent evidence to
  /// `awaitConsent` for the native sheet. No protected read, Rust adoption or
  /// storage mutation starts until `confirmAdoption` redeems that evidence; the
  /// OS prompt then uses a fresh context. The target is always this build's
  /// network.
  func adoptNetwork(id: String, deadline: TimeInterval,
                    awaitConsent: @escaping (IOSAdoptionConsent) -> Void,
                    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let failure = store.legacyPolicyFailure { completion(.failure(failure)); return }
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let currentTime = now()
    guard deadline.isFinite, deadline > currentTime, deadline - currentTime <= 120 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { _ in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return .inactive }
      var begin = sessions.beginAdoption()
      defer { withUnsafeMutableBytes(of: &begin) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.handle) { $0.contains(where: { $0 != 0 }) }
      guard begin.status == 0, nonzero else {
        lifetime.cancel(ticket)
        guard !nonzero, [UInt32(4), 7, 11].contains(begin.status) else { latchCleanupFault(custody); return .storage }
        return begin.status == 4 ? .busy : begin.status == 11 ? .networkMismatch : .unavailable
      }
      let owner = IOSAdoptionOwner(id: id, handle: &begin.handle)
      let operation = Operation(ticket: ticket, intent: .adopt(owner), custody: custody, context: nil) { result in
        switch result {
        case .success(.adopted): completion(.success(()))
        case .failure(let failure): completion(.failure(failure))
        case .success: self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      operation.awaitConsent = awaitConsent
      start(operation)
      continueAdoption(operation, owner, after: nil)
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  /// Native sheet final action only. Redeems the one-use evidence for the
  /// current exact owner, then starts the fresh authenticated read. A stale or
  /// foreign token has no effect on the current owner; an expired or inactive
  /// one retires it.
  @discardableResult
  func confirmAdoption(_ consent: IOSAdoptionConsent) -> Bool {
    precondition(Thread.isMainThread)
    guard let operation, case .adopt(let owner) = operation.intent, operation.consent === consent else {
      consent.revoke(); return false
    }
    operation.consent = nil
    guard consent.redeem(owner: owner, ticket: operation.ticket, now: now()) else {
      retire(operation, failure: lifetime.currentFailure(operation.ticket) ?? .expired); return false
    }
    guard operation.custody.isCurrent, lifetime.commitIfActive(operation.ticket, { true }) == true else {
      retire(operation, failure: lifetime.currentFailure(operation.ticket) ?? .cancelled); return false
    }
    let context = LAContext()
    context.touchIDAuthenticationAllowableReuseDuration = 0
    // Reconciliation changes no network; its prompt does not claim one.
    context.localizedReason = owner.path == .adopt ? "Authenticate to keep using this vault on Zcash Mainnet."
      : "Authenticate to finish this vault's Zcash Mainnet update."
    operation.context = context
    continueAdoption(operation, owner, after: .adoptionConsented)
    return true
  }

  /// Exact-id cancellation. Before the commit point it preserves the legacy
  /// record; afterwards the original completion reports the committed outcome.
  func cancelAdoption(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let operation, case .adopt(let owner) = operation.intent, owner.id == id else { return false }
    retire(operation, failure: .cancelled)
    return true
  }

  /// Runs one adoption phase on the serial worker. Each storage step runs
  /// inside the lifetime commit gate, so background is ordered before or after
  /// it. Authentication runs outside every lock; between phases delivery waits
  /// for the foreground exactly like other protected results.
  private func continueAdoption(_ operation: Operation, _ owner: IOSAdoptionOwner, after phase: IOSVaultReadResult?) {
    let ticket = operation.ticket, custody = operation.custody
    // Only the read-only preflight runs before a redeemed consent creates the context.
    let context = operation.context
    guard (phase == nil) == (context == nil) else { retire(operation, failure: .storage); return }
    let isCurrent = { self.lifetime.isCurrent(ticket) && custody.isCurrent }
    let beginRead = { custody.isCurrent && self.lifetime.beginProtectedRead(ticket) }
    let endRead = { self.lifetime.endProtectedRead(ticket) }
    let commit: (() -> Result<IOSVaultReadResult, IOSVaultFailure>) -> Result<IOSVaultReadResult, IOSVaultFailure> = { body in
      self.lifetime.commitIfActive(ticket) { custody.isCurrent ? body() : .failure(.cancelled) }
        ?? .failure(self.lifetime.currentFailure(ticket) ?? .cancelled)
    }
    worker.async {
      var result: Result<IOSVaultReadResult, IOSVaultFailure>
      switch phase {
      case nil:
        // Metadata only: marker form and attribute presence select disclosure.
        switch self.store.adoptionPreflight() {
        case .failure(let failure): result = .failure(failure)
        case .success(let path):
          owner.select(path)
          result = isCurrent() ? .success(.adoptionPrepared) : .failure(.cancelled)
        }
      case .adoptionConsented?:
        // The held storage owner excludes other mutation; a changed form still
        // fails closed rather than reading under a disclosure the user did not see.
        guard let context else { result = .failure(.storage); break }
        switch self.store.adoptionPreflight() {
        case .failure(let failure): result = .failure(failure)
        case .success(let path) where path == owner.path:
          result = isCurrent() ? self.store.adoptionRead(owner, context: context, isCurrent: isCurrent,
                                                         beginRead: beginRead, endRead: endRead) : .failure(.cancelled)
        case .success: result = .failure(.storage)
        }
      case .adoptionRead?:
        guard let context else { result = .failure(.storage); break }
        result = commit { self.store.stageAdoption(owner).map { .adoptionRead } }
        if case .success = result {
          #if DEBUG
          self.beforeAdoptionReadback?()
          #endif
          result = self.store.verifyStaged(owner, context: context, isCurrent: isCurrent,
                                           beginRead: beginRead, endRead: endRead)
        }
      case .adoptionVerified?:
        #if DEBUG
        self.beforeAdoptionCommit?()
        #endif
        result = commit { self.store.commitAdoption(owner) }
      default: result = .failure(.storage)
      }
      if case .failure = result { self.store.rollbackStaged(owner) }
      DispatchQueue.main.async {
        if case .failure(.adoptionUncertain) = result { self.lifetime.latchAdoptionUncertain() }
        guard self.operation === operation else { return }
        operation.ready = result
        self.deliver(operation, result)
      }
    }
  }

  func finishSigning(binding: SealNativeBinding, deadline: TimeInterval,
                     completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    finishSigning(deadline: deadline, begin: { self.sessions.begin(binding) }, completion: completion)
  }

  /// The keyless scanner already owns `handle`. The process viewing context
  /// returns only strict public review facts plus the complete native binding;
  /// no protected custody read occurs before review.
  func reviewSharedSpend(handle: SealNativeToken, deadline: TimeInterval,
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
      let operation = Operation(ticket: ticket, intent: .read(.sharedSpendReview(owner)), custody: custody,
                                context: nil) { result in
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
      let begunValue: SealNativeLeaseResult?
      switch binding.profile {
      case .ordinary: begunValue = binding.withValue { sessions.beginSpend($0) }
      case .linkedTexV1: begunValue = binding.withLinkedTexValue { sessions.beginLinkedTex($0) }
      case .transparentOperationV1:
        begunValue = binding.withTransparentOperationValue { sessions.beginTransparentOperation($0) }
      }
      guard var begun = begunValue else { return .inactive }
      defer { withUnsafeMutableBytes(of: &begun.lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begun.lease) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero else {
        guard !nonzero else { latchCleanupFault(custody); return .storage }
        switch begun.status {
        case 3: return .native
        case 4: return .busy
        case 5: return .expired
        case 7: return .unavailable
        default: return .native
        }
      }
      let phase = sessions.phaseSpend(begun.lease)
      guard phase.status == 0, phase.phase == 6, phase.remaining_ms > 0 else {
        let status = binding.profile.usesGenericNativeLifetime
          ? sessions.abortSigning(begun.lease) : sessions.abortSpend(begun.lease)
        let released = [UInt32(0), 5, 6].contains(status)
        if !released { latchCleanupFault(custody); return .storage }
        return phase.status == 5 ? .expired : .native
      }
      let deadline = now() + TimeInterval(phase.remaining_ms) / 1_000
      guard let ticket = lifetime.reserve(deadline: deadline) else {
        let status = binding.profile.usesGenericNativeLifetime
          ? sessions.abortSigning(begun.lease) : sessions.abortSpend(begun.lease)
        let released = [UInt32(0), 5, 6].contains(status)
        if !released { latchCleanupFault(custody); return .storage }
        return .inactive
      }
      let owner = IOSSharedSpendLeaseOwner(taking: &begun.lease, profile: binding.profile)
      read(ticket: ticket, intent: .sharedSpendFinish(owner), custody: custody,
           admissionTicket: admissionTicket,
           reason: "Authenticate to sign the reviewed transaction.") { result in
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
  func renderSharedSpend(lease: SealNativeToken, response: IOSSharedSpendCanonicalResponse,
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
  func reviewSigningRound(token: SealNativeToken, deadline: TimeInterval,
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
                                custody: custody, context: nil) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.signingRoundReview(let review)): completion(.success(review))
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
  func finishSigningRound(review: SealNativeToken, binding: [UInt8], deadline _: TimeInterval,
                          completion: @escaping SigningRoundFinishCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    guard binding.count == 32 else { completion(.failure(.invalidInput)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      var begun = binding.withUnsafeBufferPointer { sessions.approveRound(review, $0) }
      defer { withUnsafeMutableBytes(of: &begun.lease) { IOSSharedSpendBinding.erase($0) } }
      let nonzero = withUnsafeBytes(of: begun.lease) { $0.contains { $0 != 0 } }
      guard begun.status == 0, nonzero, begun.remaining_ms > 0 else {
        if nonzero { latchCleanupFault(custody); return .storage }
        switch begun.status {
        case 4: return .busy
        case 5: return .expired
        case 7, 14, 15: return .unavailable
        case 13: return .resourceLimit
        default: return .native
        }
      }
      let nativeDeadline = now() + TimeInterval(begun.remaining_ms) / 1_000
      guard let ticket = lifetime.reserve(deadline: nativeDeadline) else {
        // The terminal owner retained by IOSSigningRoundCoordinator performs
        // exact cleanup; this lease is never exposed or reused here.
        return .inactive
      }
      let owner = IOSSigningRoundLeaseOwner(taking: &begun.lease)
      read(ticket: ticket, intent: .signingRoundFinish(owner), custody: custody,
           admissionTicket: admissionTicket,
           reason: "Authenticate to sign the reviewed transaction.") { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.signingRoundResponse(let response, let remainingMs)):
          completion(.success((response, remainingMs)))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  func redisplaySigningRound(response: SealRoundResponseHandle, deadline: TimeInterval,
                             completion: @escaping SigningRoundRedisplayCompletion) {
    precondition(Thread.isMainThread)
    guard deadline.isFinite, deadline > now(), deadline - now() <= 300 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let ticket = admission.ticket()
    worker.async {
      guard custody.isCurrent, self.now() < deadline, self.admission.isCurrent(ticket) else {
        DispatchQueue.main.async { custody.close(released: !self.hasCleanupFault); completion(.failure(.cancelled)) }
        return
      }
      let native = self.sessions.redisplayRound(response)
      let buffer = IOSNativeVaultBuffer(native)
      let parsed: Result<(IOSSigningRoundFrames, UInt32), IOSVaultFailure>
      if native.status == 0, native.remaining_ms > 0,
         let frames = buffer.withBytes({ IOSSigningRoundFrames(bytes: $0) }) ?? nil {
        parsed = .success((frames, native.remaining_ms))
      } else {
        switch native.status {
        case 5: parsed = .failure(.expired)
        case 13: parsed = .failure(.resourceLimit)
        default: parsed = .failure(.native)
        }
      }
      DispatchQueue.main.async {
        if !custody.isCurrent, case .success(let value) = parsed {
          value.0.close(); completion(.failure(.cancelled))
        } else { completion(parsed) }
        custody.close(released: !self.hasCleanupFault)
      }
    }
  }

  func finishIndependentBatch(binding: SealNativeBatchBinding, deadline: TimeInterval,
                              completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    finishSigning(deadline: deadline, begin: { self.sessions.beginIndependentBatch(binding) }, completion: completion)
  }

  private func finishSigning(deadline: TimeInterval, begin: () -> SealNativeLeaseResult,
                             completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let currentTime = now()
    guard deadline.isFinite, deadline > currentTime, deadline - currentTime <= 120 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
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
        case 1, 2, 3: return .native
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
           admissionTicket: admissionTicket,
           reason: "Authenticate to sign the reviewed transaction.") { result in
        completion(result.map { _ in () })
      }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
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

  func exportAccount(id: String, deadline: TimeInterval, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let currentTime = now()
    guard deadline.isFinite, deadline > currentTime, deadline - currentTime <= 120 else {
      completion(.failure(.expired)); return
    }
    guard var intent = IOSAccountReveal.intentBytes(id) else { completion(.failure(.native)); return }
    defer { intent.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return .inactive }
      var begin = intent.withUnsafeBufferPointer {
        sessions.beginAccountExport(.pairingContext, $0)
      }
      defer { withUnsafeMutableBytes(of: &begin.lease) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.lease) { $0.contains { $0 != 0 } }
      guard begin.status == 0, nonzero else {
        lifetime.cancel(ticket)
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
      let owner = IOSAccountExportOwner(
        id: id, kind: .pairingContext, deadline: deadline, token: &begin.lease,
        cancel: sessions.cancelAccountExport
      )
      read(ticket: ticket, intent: .exportAccount(owner), custody: custody,
           admissionTicket: admissionTicket,
           reason: "Authenticate to reveal this account's viewing key.", completion: displayCompletion(completion))
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  /// Reserves the sole pending native context before the modal accepts input.
  /// The completion is terminal for this id; attempt-level credential failures
  /// are returned by `submitPassphrase`/`retryPassphraseAuthentication`.
  func beginPassphrase(
    id: String, deadline: TimeInterval,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> IOSVaultFailure? {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { return failure }
    let currentTime = now()
    guard deadline.isFinite, deadline > currentTime, deadline - currentTime <= 120 else { return .expired }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { return (error as? IOSVaultFailure) ?? .storage }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { _ in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return .inactive }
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
        id: id, deadline: deadline, token: &begun.context,
        cancel: sessions.cancelPassphraseContext)
      let operation = Operation(
        ticket: ticket, intent: .read(.passphrase(owner)), custody: custody, context: nil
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
          owner.id == id, operation.context == nil else {
      completion(.failure(.cancelled)); return
    }
    if let failure = lifetime.currentFailure(operation.ticket) {
      retire(operation, failure: failure)
      return
    }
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
    case 0?: startPassphraseAuthentication(operation, completion: completion)
    case 5?: retire(operation, failure: .expired)
    case 13?: completion(.failure(.resourceLimit))
    case 16?: completion(.failure(.passphraseMismatch))
    case 1?: completion(.failure(.invalidInput))
    case nil: completion(.failure(.cancelled))
    default:
      retire(operation, failure: .native)
    }
  }

  func retryPassphraseAuthentication(
    id: String, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let operation, case .read(.passphrase(let owner)) = operation.intent,
          owner.id == id, owner.canRetryAuthentication, operation.context == nil else {
      completion(.failure(.cancelled)); return
    }
    if let failure = lifetime.currentFailure(operation.ticket) {
      retire(operation, failure: failure)
      return
    }
    startPassphraseAuthentication(operation, completion: completion)
  }

  private func startPassphraseAuthentication(
    _ operation: Operation, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    guard case .read(.passphrase(let owner)) = operation.intent,
          operation.context == nil else { completion(.failure(.busy)); return }
    let context = LAContext()
    context.touchIDAuthenticationAllowableReuseDuration = 0
    context.localizedReason = "Unlock Vizor Vault to open this passphrase wallet."
    operation.context = context
    operation.passphraseAttempt = completion
    let admissionTicket = admission.ticket()
    worker.async {
      let result = self.store.useProtected(
        context: context, intent: .passphrase(owner), admission: self.admission,
        admissionTicket: admissionTicket,
        isCurrent: { self.lifetime.isCurrent(operation.ticket) && operation.custody.isCurrent },
        beginRead: { operation.custody.isCurrent && self.lifetime.beginProtectedRead(operation.ticket) },
        endRead: { self.lifetime.endProtectedRead(operation.ticket) }, now: self.now)
      DispatchQueue.main.async {
        guard self.operation === operation else { (try? result.get())?.closePresentation(); return }
        operation.ready = result
        self.deliver(operation, result)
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

  func revealPhrase(id: String, deadline: TimeInterval, conceal: @escaping (IOSVaultFailure) -> Void,
                    completion: @escaping PhraseCompletion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let currentTime = now()
    guard deadline.isFinite, deadline > currentTime, deadline - currentTime <= 120 else { completion(.failure(.expired)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var retained = false
    defer { if !retained { custody.close(released: !hasCleanupFault) } }
    let failure: IOSVaultFailure? = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return .inactive }
      var begin = sessions.beginPhrase()
      defer { withUnsafeMutableBytes(of: &begin) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let nonzero = withUnsafeBytes(of: begin.handle) { $0.contains(where: { $0 != 0 }) }
      guard begin.status == 0, nonzero else {
        lifetime.cancel(ticket)
        // Only documented keyless rejection is safe to classify as not admitted.
        // An ambiguous result never permits a global reset of another owner.
        guard !nonzero, [UInt32(4), 7].contains(begin.status) else {
          latchCleanupFault(custody); return .storage
        }
        return begin.status == 4 ? .busy : .unavailable
      }
      let owner = IOSPhraseOwner(id: id, deadline: deadline, handle: &begin.handle, conceal: conceal)
      read(ticket: ticket, intent: .phrase(owner), custody: custody, admissionTicket: admissionTicket,
           reason: "Authenticate to view your recovery words.") { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.phrase(let words)): completion(.success(words))
        case .success: self.latchCleanupFault(); completion(.failure(.storage))
        }
      }
      retained = true
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  func closePhrase(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let operation, case .read(.phrase(let owner)) = operation.intent, owner.id == id {
      cleanupWaiters.append { completion($0.map { true }) }
      retire(operation, failure: .cancelled)
    } else if retiringPhraseId == id {
      cleanupWaiters.append { completion($0.map { true }) }
    } else { completion(hasCleanupFault ? .failure(.storage) : .success(false)) }
  }

  func beginReviewScan(deadline: TimeInterval, completion: @escaping ScanCompletion) {
    beginReviewScan(profile: .ordinary, deadline: deadline, completion: completion)
  }

  /// Native product admission only. No Flutter channel calls this method.
  func beginMultipleRecipientReviewScan(deadline: TimeInterval, completion: @escaping ScanCompletion) {
    beginReviewScan(profile: .multipleRecipientV1, deadline: deadline, completion: completion)
  }

  func beginIndependentBatchReviewScan(deadline: TimeInterval, completion: @escaping ScanCompletion) {
    beginReviewScan(profile: .independentTransactionBatchV1, deadline: deadline, completion: completion)
  }

  private func beginReviewScan(
    profile: IOSVaultReviewProfile,
    deadline: TimeInterval,
    completion: @escaping ScanCompletion
  ) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    guard deadline.isFinite, deadline > now(), deadline - now() <= 120 else {
      completion(.failure(.expired)); return
    }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let accepted = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return false }
      let owner = IOSVaultScanHandleOwner(deadline: deadline, cancel: sessions.cancelHandle)
      let operation = Operation(ticket: ticket, intent: .read(.reviewScan(owner, profile)), custody: custody,
                                context: nil) { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.reviewScan(let owner)): completion(.success(owner))
        case .success:
          self.latchCleanupFault()
          completion(.failure(.storage))
        }
      }
      start(operation)
      worker.async {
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

  func verifyAddress(handle: SealNativeToken, candidate: IOSAddressBytes, deadline: TimeInterval, completion: @escaping AddressCompletion) {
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
            guard (1...128).contains(bytes.count), seal_address_validate_candidate(bytes.baseAddress, bytes.count) == 0 else { return nil }
            return IOSAddressVerificationInput(handle, bytes)
          }) ?? nil else { completion(.failure(.native)); return }
    let accepted = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: deadline) else { return false }
      let operation = Operation(ticket: ticket, intent: .read(.addressVerify(input)), custody: custody,
                                context: nil) { result in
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
  func transferReviewScan(handle: SealNativeToken, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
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
    operation.context?.invalidate()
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
                    reason: String, completion: @escaping NativeCompletion) {
    let context = LAContext()
    context.touchIDAuthenticationAllowableReuseDuration = 0
    context.localizedReason = reason
    let operation = Operation(ticket: ticket, intent: .read(intent), custody: custody, context: context, completion: completion)
    start(operation)
    worker.async {
      let result = self.store.useProtected(context: context, intent: intent,
        admission: self.admission, admissionTicket: admissionTicket,
        isCurrent: { self.lifetime.isCurrent(ticket) && custody.isCurrent },
        beginRead: { custody.isCurrent && self.lifetime.beginProtectedRead(ticket) },
        endRead: { self.lifetime.endProtectedRead(ticket) }, now: self.now)
      #if DEBUG
      if case .reviewScan = intent { self.beforeReviewDelivery?() }
      if case .addressVerify = intent { self.beforeAddressDelivery?() }
      #endif
      DispatchQueue.main.async {
        guard self.operation === operation else { (try? result.get())?.closePresentation(); return }
        operation.ready = result
        self.deliver(operation, result)
      }
    }
  }

  private func start(_ operation: Operation) {
    self.operation = operation
    let timer = DispatchWorkItem { [weak self, weak operation] in
      guard let self, let operation, self.operation === operation else { return }
      self.retire(operation, failure: .expired)
    }
    operation.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, operation.ticket.deadline - now()), execute: timer)
  }

  private func deliver(_ operation: Operation, _ result: Result<IOSVaultReadResult, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard self.operation === operation, !operation.delivered else { return }
    guard operation.custody.isCurrent else { retire(operation, failure: .cancelled); return }
    if let failure = lifetime.currentFailure(operation.ticket) { retire(operation, failure: failure); return }
    // Authentication can temporarily deactivate the scene. The same private
    // response owner waits behind the privacy cover until active or cancelled.
    guard lifetime.commitIfActive(operation.ticket, { true }) == true else { return }
    switch result {
    case .failure(let failure):
      if case .read(.passphrase(let owner)) = operation.intent,
         owner.canRetryAuthentication,
         [.cancelled, .denied, .unavailable].contains(failure) {
        operation.ready = nil
        operation.context?.invalidate()
        operation.context = nil
        let callback = operation.passphraseAttempt
        operation.passphraseAttempt = nil
        callback?(.failure(failure))
        return
      }
      let invalidateViewing = protectedCustodyFault(operation.intent, failure)
      if invalidateViewing { viewingBootstrap = .invalidated }
      if case .read(.viewingInstall) = operation.intent {
        viewingBootstrap = [.cancelled, .denied, .expired].contains(failure)
          ? .retryRequired(failure) : .invalidated
      }
      if case .read(.phrase) = operation.intent, failure == .storage { latchCleanupFault() }
      retire(operation, failure: failure, invalidateViewing: invalidateViewing)
    case .success(.viewingPrepared(let owner, let observation)):
      // Rust has consumed and erased its seed copy. End the protected read and
      // release the platform custody owner before publishing the process view.
      self.operation = nil
      operation.ready = nil
      operation.timer?.cancel()
      operation.context?.invalidate()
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
      operation.context?.invalidate()
      operation.context = nil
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
    case .success(.adoptionPrepared):
      // Hand one-use evidence to the native sheet only while active and current.
      guard case .adopt(let owner) = operation.intent, operation.consent == nil,
            let awaitConsent = operation.awaitConsent else { retire(operation, failure: .storage); return }
      operation.ready = nil
      operation.awaitConsent = nil
      let consent = IOSAdoptionConsent(owner: owner, disclosure: owner.path == .adopt ? .useOnMainnet : .finishUpdate,
                                       ticket: operation.ticket)
      operation.consent = consent
      awaitConsent(consent)
    case .success(.adoptionConsented):
      retire(operation, failure: .storage)
    case .success(.adoptionRead), .success(.adoptionVerified):
      guard case .adopt(let owner) = operation.intent, case .success(let phase) = result else {
        retire(operation, failure: .storage); return
      }
      operation.ready = nil
      continueAdoption(operation, owner, after: phase)
    case .success(let response):
      operation.ready = nil
      operation.context?.invalidate()
      let callback = operation.completion
      operation.completion = nil
      let releaseImmediately: Bool
      switch response {
      case .created, .inventory, .sharedSpendReview, .sharedSpendResponse,
           .signingRoundReview, .signingRoundResponse, .passphraseOpened:
        releaseImmediately = true
      case .adopted:
        guard case .adopt(let owner) = operation.intent else {
          operation.completion = callback
          latchCleanupFault(); retire(operation, failure: .storage); return
        }
        // The exact Rust owner is retired before custody admission reopens.
        self.operation = nil
        operation.timer?.cancel()
        lifetime.beginCleanup(operation.ticket)
        let released = admission.transition { owner.cancel(sessions) }
        worker.async {
          owner.eraseRecord()
          DispatchQueue.main.async {
            self.lifetime.finishCleanup(released: released)
            operation.custody.close(released: released && !self.hasCleanupFault)
            self.notifyCleanupWaiters()
            callback?(released ? .success(.adopted) : .failure(.storage))
          }
        }
        return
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
    case .read(.sign), .read(.sharedSpendFinish), .read(.signingRoundFinish), .read(.exportAccount),
         .read(.phrase), .read(.viewingInstall), .read(.passphrase):
      performsFreshProtectedRead = true
    default:
      performsFreshProtectedRead = false
    }
    guard performsFreshProtectedRead else { return false }
    return [.custodyMissing, .custodyCorrupt, .networkMismatch,
            .adoptionRequired, .adoptionIncomplete].contains(failure)
  }

  private func retire(
    _ operation: Operation,
    failure: IOSVaultFailure?,
    invalidateViewing: Bool = false
  ) {
    guard self.operation === operation else { return }
    if case .read(.viewingInstall) = operation.intent {
      let outcome = failure ?? .cancelled
      viewingBootstrap = [.cancelled, .denied, .expired].contains(outcome)
        ? .retryRequired(outcome) : .invalidated
    }
    lifetime.beginCleanup(operation.ticket)
    self.operation = nil
    operation.timer?.cancel()
    operation.context?.invalidate()
    operation.consent?.revoke()
    operation.consent = nil
    operation.awaitConsent = nil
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
    // After the commit point cancellation cannot undo adoption: report the
    // committed outcome instead of a cancellation.
    var failure = failure
    var committedAdoption = false
    if case .adopt(let owner) = operation.intent, let outcome = owner.committed {
      switch outcome {
      case .success: committedAdoption = true; failure = nil
      case .failure(let committed): failure = committed
      }
    }
    // Never wait for the C-ABI confirmation lock on the lifecycle/main thread.
    // The serial worker erases borrowed answers after in-flight derivation.
    worker.async {
      if case .create(_, let answers, _) = operation.intent { answers.erase() }
      if case .read(.sign(let lease)) = operation.intent { lease.close() }
      if case .read(.sharedSpendReview(let owner)) = operation.intent {
        _ = owner.close(cancel: self.sessions.cancelHandle)
      }
      if case .read(.sharedSpendFinish(let owner)) = operation.intent {
        _ = self.closeSharedSpend(owner)
      }
      if case .read(.signingRoundFinish(let owner)) = operation.intent { owner.close() }
      if case .read(.addressVerify(let input)) = operation.intent { input.close() }
      if case .read(.phrase(let owner)) = operation.intent { owner.close() }
      if case .read(.viewingInstall(let owner)) = operation.intent {
        _ = owner.cancel()
      }
      if case .adopt(let owner) = operation.intent { self.store.rollbackStaged(owner) }
      let exactReleased: Bool
      if case .read(.reviewScan(let owner, _)) = operation.intent { exactReleased = owner.close() }
      else if case .read(.exportAccount(let owner)) = operation.intent { exactReleased = owner.close() }
      else if case .read(.passphrase(let owner)) = operation.intent { exactReleased = owner.cancel() }
      else { exactReleased = true }
      let verifiedRelease = exactReleased && released && viewingReleased
      DispatchQueue.main.async {
        self.lifetime.finishCleanup(released: verifiedRelease)
        operation.custody.close(released: verifiedRelease && !self.hasCleanupFault)
        if case .read(.phrase(let owner)) = operation.intent, self.retiringPhraseId == owner.id { self.retiringPhraseId = nil }
        if case .read(.passphrase(let owner)) = operation.intent, self.retiringPassphraseId == owner.id {
          self.retiringPassphraseId = nil
        }
        self.notifyCleanupWaiters()
        if committedAdoption { callback?(self.hasCleanupFault ? .failure(.storage) : .success(.adopted)) }
        else if let failure { callback?(.failure(self.hasCleanupFault ? .storage : failure)) }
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
      // The accepted nonzero lease has exact provenance. InvalidLease proves
      // it is absent, including renderer cleanup or a newer owner; never reset.
      return lease.withToken { [UInt32(0), 5, 6].contains(sessions.abortSigning($0)) } ?? false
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
    case .read(.viewingInstall(let owner)):
      return owner.cancel()
    case .read(.passphrase):
      // The exact token may need bounded Pending/Expired polling while a
      // prepare claim drains. The serial cleanup worker owns that wait.
      return true
    case .read(.exportAccount(let owner)):
      return owner.requestCancellation()
    case .read(.reviewScan): return true
    case .read(.addressVerify(let input)):
      return input.withToken { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    case .adopt(let owner): return owner.cancel(sessions)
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
           .success(.passphrasePrepared), .success(.passphraseOpened),
           .success(.adopted), .success(.adoptionPrepared), .success(.adoptionConsented),
           .success(.adoptionRead), .success(.adoptionVerified):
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
