import Foundation
import LocalAuthentication
import Security

struct IOSWalletRootIdentity: Equatable {
  static let bound = IOSWalletRootIdentity()
  let service = "com.keplr.vizor.vault.wallet-root.v1"
  let account = "multi-wallet-root"
  let marker = Data("vizor-vault/multi-wallet-root/v1/64/device-passcode".utf8)
}

enum IOSWalletRootQueries {
  static let recordBytes = 64
  static func identity(_ value: IOSWalletRootIdentity = .bound) -> [String: Any] {
    let context = LAContext()
    context.interactionNotAllowed = true
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: value.service,
      kSecAttrAccount as String: value.account,
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
      kSecUseAuthenticationContext as String: context,
    ]
  }
  static func addition(_ value: CFData) -> CFDictionary {
    var query = identity()
    query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    query[kSecAttrGeneric as String] = IOSWalletRootIdentity.bound.marker
    query[kSecValueData as String] = value
    return query as CFDictionary
  }
  static func retrieval(returnData: Bool) -> CFDictionary {
    var query = identity()
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnAttributes as String] = true
    query[kSecReturnData as String] = returnData
    return query as CFDictionary
  }
  #if DEBUG
  // Isolated test fixtures clear their own root item.
  static func removal() -> CFDictionary { identity() as CFDictionary }
  #endif
  private static func validate(
    _ attributes: CFDictionary,
    requireData: Bool,
    mismatch: (IOSVaultInspectionIssue) -> Error
  ) throws -> CFData? {
    func value(_ key: CFString) -> CFTypeRef? {
      guard let raw = CFDictionaryGetValue(attributes, Unmanaged.passUnretained(key).toOpaque()) else { return nil }
      return unsafeBitCast(raw, to: CFTypeRef.self)
    }
    func equals(_ actual: CFTypeRef?, _ expected: CFTypeRef, _ type: CFTypeID) -> Bool {
      guard let actual, CFGetTypeID(actual) == type else { return false }
      return CFEqual(actual, expected)
    }
    let identity = IOSWalletRootIdentity.bound
    guard equals(value(kSecAttrService), identity.service as CFString, CFStringGetTypeID())
    else { throw mismatch(.serviceMismatch) }
    guard equals(value(kSecAttrAccount), identity.account as CFString, CFStringGetTypeID())
    else { throw mismatch(.accountMismatch) }
    guard equals(
      value(kSecAttrAccessible), kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      CFStringGetTypeID())
    else { throw mismatch(.accessibilityMismatch) }
    guard equals(value(kSecAttrGeneric), identity.marker as CFData, CFDataGetTypeID())
    else { throw mismatch(.policyMismatch) }
    // Security.framework materializes an opaque accessibility-only access
    // control even when addition specified no ACL. Its presence/CFEqual cannot
    // establish auth flags. The former WhenPasscodeSet class is rejected above;
    // every lookup independently forbids UI, including the actual data read.
    if let access = value(kSecAttrAccessControl) {
      guard CFGetTypeID(access) == SecAccessControlGetTypeID() else {
        throw mismatch(.accessControlMismatch)
      }
    }
    if let synchronizable = value(kSecAttrSynchronizable) {
      let type = CFGetTypeID(synchronizable)
      if type == CFBooleanGetTypeID() {
        guard !CFBooleanGetValue(unsafeBitCast(synchronizable, to: CFBoolean.self))
        else { throw mismatch(.synchronizationMismatch) }
      } else if type == CFNumberGetTypeID() {
        var number = 0.0
        guard CFNumberGetValue(
          unsafeBitCast(synchronizable, to: CFNumber.self), .doubleType, &number), number == 0
        else { throw mismatch(.synchronizationMismatch) }
      } else { throw mismatch(.synchronizationMismatch) }
    }
    guard requireData else {
      guard value(kSecValueData) == nil else { throw mismatch(.unexpectedData) }
      return nil
    }
    guard let raw = value(kSecValueData), CFGetTypeID(raw) == CFDataGetTypeID() else {
      throw mismatch(.unexpectedData)
    }
    let data = unsafeBitCast(raw, to: CFData.self)
    guard CFDataGetLength(data) == recordBytes else { throw mismatch(.keychainCorrupt) }
    return data
  }

  static func validate(_ attributes: CFDictionary, requireData: Bool) throws -> CFData? {
    try validate(attributes, requireData: requireData) { _ in IOSVaultFailure.custodyCorrupt }
  }

  static func validateForObservation(
    _ attributes: CFDictionary,
    requireData: Bool
  ) throws -> CFData? {
    try validate(attributes, requireData: requireData) { issue in
      IOSWalletRootObservationError(
        failure: .custodyCorrupt,
        issue: issue)
    }
  }
}

struct IOSWalletRootObservationError: Error {
  let failure: IOSVaultFailure
  let issue: IOSVaultInspectionIssue
}

final class IOSWalletRootStore {
  let keychain: IOSVaultKeychain
  init(keychain: IOSVaultKeychain = IOSSystemVaultKeychain()) {
    self.keychain = keychain
  }

  func present() throws -> Bool {
    let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: false))
    switch status {
    case errSecItemNotFound: return false
    case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
      throw IOSVaultFailure.custodyCorrupt
    case errSecSuccess:
      guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else { throw IOSVaultFailure.custodyCorrupt }
      _ = try IOSWalletRootQueries.validate(unsafeBitCast(object, to: CFDictionary.self), requireData: false)
      return true
    default: throw IOSVaultFailure.keychain(status).custodyReadFailure
    }
  }

  private static func queryObservationError(_ status: OSStatus) -> IOSWalletRootObservationError {
    let issue: IOSVaultInspectionIssue
    switch status {
    case errSecInteractionNotAllowed: issue = .interactionRequired
    case errSecNotAvailable: issue = .keychainUnavailable
    case errSecDecode: issue = .keychainCorrupt
    default: issue = .keychainFailure
    }
    let failure: IOSVaultFailure
    switch status {
    case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
      failure = .custodyCorrupt
    default:
      failure = IOSVaultFailure.keychain(status).custodyReadFailure
    }
    return IOSWalletRootObservationError(
      failure: failure,
      issue: issue)
  }

  func presentForObservation() throws -> Bool {
    let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: false))
    switch status {
    case errSecItemNotFound: return false
    case errSecSuccess:
      guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else {
        throw IOSWalletRootObservationError(
          failure: .custodyCorrupt,
          issue: .keychainCorrupt)
      }
      _ = try IOSWalletRootQueries.validateForObservation(
        unsafeBitCast(object, to: CFDictionary.self),
        requireData: false)
      return true
    default:
      throw Self.queryObservationError(status)
    }
  }

  func add(_ reply: IOSWalletReply) throws -> Data {
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == IOSWalletRootQueries.recordBytes else {
      throw IOSVaultFailure.storage
    }
    return try reply.withExtra { root in
      guard root.count == IOSWalletRootQueries.recordBytes,
            let pointer = root.baseAddress,
            let value = CFDataCreateWithBytesNoCopy(nil, pointer, root.count, kCFAllocatorNull)
      else { throw IOSVaultFailure.storage }
      let storeId = Data(bytes: pointer.advanced(by: 16), count: 16)
      let status = keychain.add(IOSWalletRootQueries.addition(value))
      guard status == errSecSuccess else { throw IOSVaultFailure.keychain(status) }
      return storeId
    }
  }

  func withFreshRoot<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    try withBorrowedRoot(observing: false, body)
  }

  func withFreshRootForObservation<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    try withBorrowedRoot(observing: true, body)
  }

  struct AccessDenied: Error {}

  func withFreshRoot<T>(
    reportAuthDenial: Bool, _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    try withBorrowedRoot(observing: false, reportAuthDenial: reportAuthDenial, body)
  }

  private func withBorrowedRoot<T>(
    observing: Bool, reportAuthDenial: Bool = false, _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    // Security returns read-only CFData. Drain temporary framework references
    // on every exit and borrow the bytes directly through validation and use.
    try autoreleasepool {
      let (status, object) = keychain.copy(IOSWalletRootQueries.retrieval(returnData: true))
      guard status == errSecSuccess else {
        if reportAuthDenial && (status == errSecAuthFailed || status == errSecUserCanceled) {
          throw AccessDenied()
        }
        let error = Self.queryObservationError(status)
        if observing { throw error }
        throw error.failure
      }
      func corrupt() -> Error {
        if observing {
          return IOSWalletRootObservationError(failure: .custodyCorrupt, issue: .keychainCorrupt)
        }
        return IOSVaultFailure.custodyCorrupt
      }
      guard let object, CFGetTypeID(object) == CFDictionaryGetTypeID() else { throw corrupt() }
      let dictionary = unsafeBitCast(object, to: CFDictionary.self)
      let value = try observing
        ? IOSWalletRootQueries.validateForObservation(dictionary, requireData: true)
        : IOSWalletRootQueries.validate(dictionary, requireData: true)
      guard let data = value, let pointer = CFDataGetBytePtr(data) else { throw corrupt() }
      return try withExtendedLifetime((object, data)) {
        let root = UnsafeBufferPointer(start: pointer, count: IOSWalletRootQueries.recordBytes)
        return try body(root)
      }
    }
  }
}
