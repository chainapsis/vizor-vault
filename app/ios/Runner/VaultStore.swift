import Darwin
import Foundation
import LocalAuthentication
import Security

enum IOSVaultFailure: Error, Equatable {
  case inactive, busy, cancelled, expired, denied, unavailable
  case alreadyExists, missing, corrupt, storage, native
  case custodyMissing, custodyCorrupt

  var channelCode: String {
    switch self {
    case .custodyMissing: return "vault_custody_missing"
    case .custodyCorrupt: return "vault_custody_corrupt"
    case .alreadyExists: return "vault_already_exists"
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

protocol IOSVaultEntryAuthenticating {
  func evaluate(
    context: LAContext,
    reason: String,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  )
}

struct IOSSystemVaultEntryAuthenticator: IOSVaultEntryAuthenticating {
  func evaluate(
    context: LAContext,
    reason: String,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { accepted, error in
      guard accepted else {
        let failure: IOSVaultFailure
        if let code = (error as? LAError)?.code {
          switch code {
          case .userCancel, .appCancel, .systemCancel, .invalidContext: failure = .cancelled
          case .authenticationFailed, .biometryLockout: failure = .denied
          default: failure = .unavailable
          }
        } else {
          failure = .unavailable
        }
        completion(.failure(failure))
        return
      }
      completion(.success(()))
    }
  }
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

enum IOSVaultQueries {
  static let payloadBytes = 80
  static let policyMarker = Data("seal-vault-v1/bip39-english-24/testnet/0/80/user-presence".utf8)

  static func identity() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.chainapsis.seal.vault.v1",
      kSecAttrAccount as String: "bip39-english-24-testnet-0",
      kSecAttrSynchronizable as String: false,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  static func addition(_ value: CFData, context: LAContext) -> CFDictionary? {
    guard let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil
    ) else { return nil }
    var query = identity()
    query[kSecAttrAccessControl as String] = access
    query[kSecAttrGeneric as String] = policyMarker
    query[kSecValueData as String] = value
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func retrieval(context: LAContext) -> CFDictionary {
    var query = identity()
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnData as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func inventory(context: LAContext) -> CFDictionary {
    var query = identity()
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    query[kSecReturnAttributes as String] = true
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
  }

  static func removal(context: LAContext) -> CFDictionary {
    var query = identity()
    query[kSecUseAuthenticationContext as String] = context
    return query as CFDictionary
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
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    let status = keychain.delete(IOSVaultQueries.removal(context: context))
    guard status == errSecSuccess || status == errSecItemNotFound else { throw IOSVaultFailure.storage }
    try requireAbsent(keychain)
    // The installation expectation is the last persistent item removed.
    try prepared.removeVerified()
    try prepared.requireAbsent()
    try requireAbsent(keychain)
  }

  private static func requireAbsent(_ keychain: IOSVaultKeychain) throws {
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    let (status, result) = keychain.copy(IOSVaultQueries.inventory(context: context))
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
}

/// A bounded failure location only; never item values, payloads or OS error text.
struct IOSVaultInventoryObservation {
  let state: IOSVaultInventory
  let issue: IOSVaultInspectionIssue?

  init(_ state: IOSVaultInventory, _ issue: IOSVaultInspectionIssue? = nil) {
    self.state = state
    self.issue = issue
  }

  var wire: [String: Any] {
    var value = state.wire
    if let issue { value["inspectionCode"] = issue.rawValue }
    return value
  }
}

/// LOCKED means public metadata matches the creation contract. It does not
/// attest ACL flags or validate payload integrity without protected retrieval.
enum IOSVaultInventory: String {
  case empty, locked, missing, inconsistent, corrupt, unavailable

  var wire: [String: Any] {
    var value: [String: Any] = ["version": 1, "state": rawValue]
    if self == .locked { value["profile"] = "ios-keychain-user-presence" }
    return value
  }

  static func inspect(keychain: IOSVaultKeychain = IOSSystemVaultKeychain(),
                      expectations: IOSVaultExpectations = IOSFileVaultExpectations.forApp()) -> Self {
    observe(keychain: keychain, expectations: expectations).state
  }

  static func observe(keychain: IOSVaultKeychain = IOSSystemVaultKeychain(),
                      expectations: IOSVaultExpectations = IOSFileVaultExpectations.forApp()) -> IOSVaultInventoryObservation {
    let context = LAContext()
    context.interactionNotAllowed = true
    context.touchIDAuthenticationAllowableReuseDuration = 0
    defer { context.invalidate() }
    return IOSVaultStorage.withLock {
      inspectUsing(keychain: keychain, context: context, readExpectation: { try expectations.read() })
    }
  }

  /// The exact native owner supplies a fresh context and handles cancellation.
  /// Never hold the storage lock while Keychain may present authentication UI.
  static func observeAuthenticated(keychain: IOSVaultKeychain,
                                   expectations: IOSVaultExpectations,
                                   context: LAContext) -> IOSVaultInventoryObservation {
    let observed = inspectUsing(keychain: keychain, context: context,
                               readExpectation: { try IOSVaultStorage.withLock { try expectations.read() } })
    guard observed.state == .locked else { return observed }
    do {
      guard try IOSVaultStorage.withLock({ try expectations.read() }) else {
        return IOSVaultInventoryObservation(.inconsistent, .markerMissing)
      }
    } catch let failure as IOSVaultFailure {
      return failure == .corrupt
        ? IOSVaultInventoryObservation(.corrupt, .markerCorrupt)
        : IOSVaultInventoryObservation(.unavailable, .markerUnavailable)
    } catch { return IOSVaultInventoryObservation(.unavailable, .markerUnavailable) }
    return observed
  }

  private static func inspectUsing(keychain: IOSVaultKeychain, context: LAContext,
                                   readExpectation: () throws -> Bool) -> IOSVaultInventoryObservation {
    let expected: Bool
    do { expected = try readExpectation() }
    catch let failure as IOSVaultFailure {
      return failure == .corrupt
        ? IOSVaultInventoryObservation(.corrupt, .markerCorrupt)
        : IOSVaultInventoryObservation(.unavailable, .markerUnavailable)
    }
    catch { return IOSVaultInventoryObservation(.unavailable, .markerUnavailable) }
    let (status, result) = keychain.copy(IOSVaultQueries.inventory(context: context))
    switch status {
    case errSecItemNotFound:
      return expected ? IOSVaultInventoryObservation(.missing, .keychainMissing) : IOSVaultInventoryObservation(.empty)
    case errSecDecode: return IOSVaultInventoryObservation(.corrupt, .keychainCorrupt)
    case errSecInteractionNotAllowed: return IOSVaultInventoryObservation(.unavailable, .interactionRequired)
    case errSecNotAvailable: return IOSVaultInventoryObservation(.unavailable, .keychainUnavailable)
    case errSecSuccess: break
    default: return IOSVaultInventoryObservation(.unavailable, .keychainFailure)
    }
    guard expected else { return IOSVaultInventoryObservation(.inconsistent, .markerMissing) }
    guard let result, CFGetTypeID(result) == CFDictionaryGetTypeID(),
          let attributes = result as? [String: Any] else { return IOSVaultInventoryObservation(.inconsistent, .attributesInvalid) }
    guard attributes[kSecAttrService as String] as? String == "com.chainapsis.seal.vault.v1"
    else { return IOSVaultInventoryObservation(.inconsistent, .serviceMismatch) }
    guard attributes[kSecAttrAccount as String] as? String == "bip39-english-24-testnet-0"
    else { return IOSVaultInventoryObservation(.inconsistent, .accountMismatch) }
    guard attributes[kSecAttrSynchronizable as String] as? Bool == false
    else { return IOSVaultInventoryObservation(.inconsistent, .synchronizationMismatch) }
    guard attributes[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String
    else { return IOSVaultInventoryObservation(.inconsistent, .accessibilityMismatch) }
    guard attributes[kSecAttrGeneric as String] as? Data == IOSVaultQueries.policyMarker
    else { return IOSVaultInventoryObservation(.inconsistent, .policyMismatch) }
    guard attributes[kSecValueData as String] == nil
    else { return IOSVaultInventoryObservation(.inconsistent, .unexpectedData) }
    guard let access = attributes[kSecAttrAccessControl as String],
          CFGetTypeID(access as CFTypeRef) == SecAccessControlGetTypeID()
    else { return IOSVaultInventoryObservation(.inconsistent, .accessControlMismatch) }
    return IOSVaultInventoryObservation(.locked)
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
      return .failure(status == 5 ? .expired : .native)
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
    if [UInt32(1), 4, 9].contains(result.status), !nonzero {
      state = .closed
      return .failure(.native)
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
  case inventory(IOSVaultInventoryObservation)
  case display(IOSVaultDisplayBuffer)
  case reviewScan(IOSVaultScanHandleOwner)
  case address(IOSAddressVerificationResult)
  case phrase(IOSPhraseWords)

  func closePresentation() {
    if case .display(let buffer) = self { buffer.close() }
    if case .address(let result) = self { result.close() }
    if case .phrase(let words) = self { words.close() }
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

private enum IOSVaultReadIntent {
  case sign(IOSSigningLeaseOwner)
  case exportAccount
  case reviewScan(IOSVaultScanHandleOwner, IOSVaultReviewProfile)
  case addressVerify(IOSAddressVerificationInput)
  case phrase(IOSPhraseOwner)
}

enum IOSVaultReviewProfile {
  case ordinary
  case multipleRecipientV1
  case independentTransactionBatchV1
}

/// Only purpose-specific operations can use a protected item. No plaintext getter.
private final class IOSVaultStore {
  private let keychain: IOSVaultKeychain
  private let sessions: IOSVaultNativeSessions
  private let expectations: IOSVaultExpectations

  init() {
    keychain = IOSSystemVaultKeychain(); sessions = IOSDirectVaultSessions()
    expectations = IOSFileVaultExpectations.forApp()
  }

  #if DEBUG
  init(testKeychain: IOSVaultKeychain, sessions: IOSVaultNativeSessions, expectations: IOSVaultExpectations) {
    keychain = testKeychain; self.sessions = sessions
    self.expectations = expectations
  }
  #endif

  func removeConfirmed() -> Result<Void, IOSVaultFailure> {
    IOSVaultRemoval.perform(keychain: keychain, expectations: expectations)
  }

  func inspectProtectedMetadata(context: LAContext) -> IOSVaultInventoryObservation {
    IOSVaultInventory.observeAuthenticated(keychain: keychain, expectations: expectations, context: context)
  }

  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval {
    try IOSVaultStorage.withLock { try expectations.prepareRemoval() }
  }

  func removeConfirmed(prepared: IOSPreparedVaultExpectationRemoval) throws {
    try IOSVaultRemoval.mutateHeld(keychain: keychain, prepared: prepared)
  }

  // Called inside the foreground commit gate. This context cannot present UI.
  func addConfirmed(_ buffer: IOSNativeVaultBuffer) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    IOSVaultStorage.withLock { addConfirmedLocked(buffer) }
  }

  private func addConfirmedLocked(_ buffer: IOSNativeVaultBuffer) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    do {
      guard try !expectations.read() else { return .failure(.alreadyExists) }
    } catch let failure as IOSVaultFailure { return .failure(failure) }
    catch { return .failure(.unavailable) }
    guard buffer.status == 0 else { return .failure(buffer.status == 5 ? .expired : .native) }
    return autoreleasepool {
      buffer.withBytes { bytes -> Result<IOSVaultReadResult, IOSVaultFailure> in
        guard bytes.count == IOSVaultQueries.payloadBytes,
              seal_vault_validate(bytes.baseAddress, bytes.count) == 0,
              let value = CFDataCreateWithBytesNoCopy(
                nil, bytes.baseAddress, bytes.count, kCFAllocatorNull
              ) else { return .failure(.corrupt) }
        let context = LAContext()
        context.interactionNotAllowed = true
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        guard let query = IOSVaultQueries.addition(value, context: context) else {
          return .failure(.unavailable)
        }
        let status = keychain.add(query)
        guard status == errSecSuccess else { return .failure(.keychain(status)) }
        do { try expectations.commitNew() }
        catch { return .failure(.storage) }
        return .success(.created)
      } ?? .failure(.native)
    }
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
    do {
      guard try IOSVaultStorage.withLock({ try expectations.read() }) else { return .failure(.custodyMissing) }
    } catch let failure as IOSVaultFailure { return .failure(failure.custodyReadFailure) }
    catch { return .failure(.unavailable) }
    return autoreleasepool {
      guard beginRead() else { return .failure(.cancelled) }
      let (status, object) = keychain.copy(IOSVaultQueries.retrieval(context: context))
      endRead()
      guard status == errSecSuccess else { return .failure(IOSVaultFailure.keychain(status).custodyReadFailure) }
      guard isCurrent() else { return .failure(.cancelled) }
      do {
        guard try IOSVaultStorage.withLock({ try expectations.read() }) else { return .failure(.custodyCorrupt) }
      } catch let failure as IOSVaultFailure { return .failure(failure.custodyReadFailure) }
      catch { return .failure(.unavailable) }
      guard let object, CFGetTypeID(object) == CFDataGetTypeID() else {
        return .failure(.custodyCorrupt)
      }
      // CFData is OS-managed. Borrow without a Swift seed array; its erasure is
      // outside our control. Rust clears its own copy before returning.
      let value = unsafeBitCast(object, to: CFData.self)
      guard CFDataGetLength(value) == IOSVaultQueries.payloadBytes,
            let pointer = CFDataGetBytePtr(value) else { return .failure(.custodyCorrupt) }
      // Validate the authenticated record before any purpose-specific primitive.
      // Generic native status codes after this point cannot prove key corruption.
      switch seal_vault_validate(pointer, IOSVaultQueries.payloadBytes) {
      case 0: break
      case 1: return .failure(.custodyCorrupt)
      default: return .failure(.native)
      }
      guard isCurrent() else { return .failure(.cancelled) }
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
      case .exportAccount:
        result = seal_vault_export(pointer, IOSVaultQueries.payloadBytes)
      case .reviewScan(let owner, let profile):
        let accepted: Result<IOSVaultReadResult, IOSVaultFailure>? = admission.dispatch(admissionTicket) {
          guard isCurrent(), owner.beginAdoption() else { return .failure(.cancelled) }
          var scan = sessions.beginReviewScan(
            profile,
            UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)
          )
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
          var value = seal_vault_verify_address(token, pointer, IOSVaultQueries.payloadBytes, candidate.baseAddress, candidate.count)
          defer { withUnsafeMutableBytes(of: &value) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
          return IOSAddressVerificationResult.accept(&value, expected: candidate).map { .address($0) }
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let result)? = verified { result.closePresentation() }
          return .failure(.cancelled)
        }
        return verified ?? .failure(.cancelled)
      }
      let buffer = IOSNativeVaultBuffer(result)
      guard isCurrent() else { return .failure(.cancelled) }
      if case .sign = intent { return buffer.publicResult(maximumBytes: 1536) }
      return buffer.publicResult()
    }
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

  func reserve(deadline: TimeInterval = .infinity) -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    guard active, pending == nil, cleanupPending == 0, !cleanupFault, now() < deadline else { return nil }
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
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult
  func beginIndependentBatch(_ binding: SealNativeBatchBinding) -> SealNativeLeaseResult
  func beginPhrase() -> SealPhraseBeginResult
  func beginReviewScan(_ profile: IOSVaultReviewProfile, _ protected: UnsafeBufferPointer<UInt8>) -> SealVaultScanResult
  func revealPhrase(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32
  func finish(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult
  func renderResponse(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult
  func abortDraft(_ token: SealNativeToken) -> UInt32
  func abortSigning(_ lease: SealNativeToken) -> UInt32
  func cancelHandle(_ handle: SealNativeToken) -> UInt32
  func reset() -> Bool
}

private struct IOSDirectVaultSessions: IOSVaultNativeSessions {
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult { seal_native_begin(binding) }
  func beginIndependentBatch(_ binding: SealNativeBatchBinding) -> SealNativeLeaseResult {
    seal_native_begin_independent_batch(binding)
  }
  func beginPhrase() -> SealPhraseBeginResult { seal_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile, _ protected: UnsafeBufferPointer<UInt8>) -> SealVaultScanResult {
    switch profile {
    case .ordinary:
      seal_vault_begin_review_scan(protected.baseAddress, protected.count)
    case .multipleRecipientV1:
      seal_vault_begin_multiple_recipient_review_scan(protected.baseAddress, protected.count)
    case .independentTransactionBatchV1:
      seal_vault_begin_independent_batch_review_scan(protected.baseAddress, protected.count)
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
  private typealias NativeCompletion = (Result<IOSVaultReadResult, IOSVaultFailure>) -> Void

  private enum Intent {
    case create(SealNativeToken, IOSVaultAnswers)
    case read(IOSVaultReadIntent)
    case inspect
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
    let context: LAContext?
    let custody: Custody
    var completion: NativeCompletion?
    var timer: DispatchWorkItem?
    var ready: Result<IOSVaultReadResult, IOSVaultFailure>?
    var response: IOSVaultReadResult?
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
  private let entryAuthenticator: IOSVaultEntryAuthenticating
  let storageGate: IOSVaultStorageGate
  private var boundStorageOwner: IOSVaultStorageGate.Owner?
  private let store: IOSVaultStore
  private let sessions: IOSVaultNativeSessions
  private let worker = DispatchQueue(label: "com.chainapsis.seal.protected-vault")
  private var operation: Operation?
  private var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var inactiveResetAttempted = false
  private var retiringPhraseId: String?

  init(admission: IOSRustAdmission, storageGate: IOSVaultStorageGate = .process) {
    self.admission = admission
    entryAuthenticator = IOSSystemVaultEntryAuthenticator()
    self.storageGate = storageGate
    now = IOSMonotonicClock.now
    lifetime = IOSVaultLifetime(now: IOSMonotonicClock.now)
    store = IOSVaultStore()
    sessions = IOSDirectVaultSessions()
  }

  #if DEBUG
  private var beforeCreateCommit: (() -> Void)?
  private var beforeReviewDelivery: (() -> Void)?
  private var beforeAddressDelivery: (() -> Void)?
  private var beforeScanTransferDrain: (() -> Void)?

  init(testKeychain: IOSVaultKeychain, testExpectations: IOSVaultExpectations,
       admission: IOSRustAdmission = IOSRustAdmission(),
       storageGate: IOSVaultStorageGate = IOSVaultStorageGate(),
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       entryAuthenticator: IOSVaultEntryAuthenticating = IOSSystemVaultEntryAuthenticator(),
       sessions: IOSVaultNativeSessions? = nil, beforeCreateCommit: (() -> Void)? = nil,
       beforeReviewDelivery: (() -> Void)? = nil, beforeScanTransferDrain: (() -> Void)? = nil,
       beforeAddressDelivery: (() -> Void)? = nil) {
    self.admission = admission
    self.entryAuthenticator = entryAuthenticator
    self.storageGate = storageGate
    self.now = now
    lifetime = IOSVaultLifetime(now: now)
    let nativeSessions = sessions ?? IOSDirectVaultSessions()
    self.sessions = nativeSessions
    self.beforeCreateCommit = beforeCreateCommit
    self.beforeReviewDelivery = beforeReviewDelivery
    self.beforeAddressDelivery = beforeAddressDelivery
    self.beforeScanTransferDrain = beforeScanTransferDrain
    store = IOSVaultStore(testKeychain: testKeychain, sessions: nativeSessions, expectations: testExpectations)
  }
  #endif

  var isBusy: Bool { lifetime.isBusy }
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
    if let owner = boundStorageOwner {
      guard owner.belongs(to: storageGate) else { throw IOSVaultFailure.cancelled }
      return Custody(owner: owner, use: try owner.acquireUse(), ownsRoot: false)
    }
    let owner = try storageGate.reserveOwner()
    do { return Custody(owner: owner, use: try owner.acquireUse(), ownsRoot: true) }
    catch { owner.close(); throw error }
  }

  private func latchCleanupFault(_ custody: Custody? = nil) {
    lifetime.latchCleanupFault()
    custody?.use.block()
    operation?.custody.use.block()
    boundStorageOwner?.block()
  }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    inactiveResetAttempted = false
    lifetime.didBecomeActive()
    if let operation, let result = operation.ready { deliver(operation, result) }
  }

  @discardableResult
  func willResignActive(allowIdleReset: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    let handoff = lifetime.willResignActive()
    if !handoff { cancelAndResetOwner(allowIdleReset: allowIdleReset) }
    return handoff
  }

  func didEnterBackground(allowIdleReset: Bool = true) {
    precondition(Thread.isMainThread)
    lifetime.didEnterBackground()
    cancelAndResetOwner(allowIdleReset: allowIdleReset)
  }

  private func cancelAndResetOwner(allowIdleReset: Bool) {
    guard !inactiveResetAttempted else { return }
    inactiveResetAttempted = true
    if let operation { retire(operation, failure: .cancelled) }
    // Retirement owns exact cleanup. Do not admit an idle reset while its
    // serial worker is draining or a signing response is still retained.
    else if !isBusy, allowIdleReset { _ = resetNativeOwner() }
  }

  func cancel(completion: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    if let completion { cleanupWaiters.append(completion) }
    if let operation { retire(operation, failure: .cancelled) }
    else { notifyCleanupWaiters() }
  }

  /// Explicit device-owner authentication precedes this attributes-only check.
  /// It has no Rust, secret-read or key-use authority.
  func inspectInventory(completion: @escaping (Result<IOSVaultInventoryObservation, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    guard let ticket = lifetime.reserve(deadline: now() + 120) else {
      custody.close(released: !hasCleanupFault)
      completion(.failure(.inactive)); return
    }
    let context = LAContext()
    context.touchIDAuthenticationAllowableReuseDuration = 0
    context.localizedReason = "Unlock Vizor Vault."
    context.interactionNotAllowed = false
    let operation = Operation(ticket: ticket, intent: .inspect, custody: custody, context: context) { result in
      switch result {
      case .success(.inventory(let observation)): completion(.success(observation))
      case .failure(let failure): completion(.failure(failure))
      case .success: completion(.failure(.storage))
      }
    }
    start(operation)
    guard lifetime.beginProtectedRead(ticket) else {
      retire(operation, failure: .cancelled)
      return
    }
    entryAuthenticator.evaluate(context: context, reason: context.localizedReason) { [weak self, weak operation] authentication in
      DispatchQueue.main.async {
        guard let self, let operation, self.operation === operation else { return }
        switch authentication {
        case .failure(let failure):
          self.lifetime.endProtectedRead(ticket)
          self.retire(operation, failure: failure)
        case .success:
          guard custody.isCurrent, self.lifetime.isCurrent(ticket) else {
            self.lifetime.endProtectedRead(ticket)
            self.retire(operation, failure: self.lifetime.currentFailure(ticket) ?? .cancelled)
            return
          }
          self.worker.async {
            let result: Result<IOSVaultReadResult, IOSVaultFailure>
            if custody.isCurrent && self.lifetime.isCurrent(ticket) {
              result = .success(.inventory(self.store.inspectProtectedMetadata(context: context)))
            } else { result = .failure(self.lifetime.currentFailure(ticket) ?? .cancelled) }
            self.lifetime.endProtectedRead(ticket)
            DispatchQueue.main.async {
              guard self.operation === operation else { return }
              operation.ready = result
              self.deliver(operation, result)
            }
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
        if case .success = result { released = true } else { released = false }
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
      let operation = Operation(ticket: ticket, intent: .create(token, answers), custody: custody, context: nil,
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
        let result = self.lifetime.commitIfActive(ticket) {
          custody.isCurrent ? self.store.addConfirmed(buffer) : .failure(.cancelled)
        }
          ?? .failure(self.lifetime.currentFailure(ticket) ?? .cancelled)
        self.deliver(operation, result)
      }
    }
    return true
  }

  func finishSigning(binding: SealNativeBinding, deadline: TimeInterval,
                     completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    finishSigning(deadline: deadline, begin: { self.sessions.begin(binding) }, completion: completion)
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

  func exportAccount(completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    if let failure = lifetime.admissionFailure { completion(.failure(failure)); return }
    let custody: Custody
    do { custody = try captureCustody() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    let accepted = admission.transitionWithTicket { admissionTicket in
      guard let ticket = lifetime.reserve(deadline: now() + 120) else { return false }
      read(ticket: ticket, intent: .exportAccount, custody: custody,
           admissionTicket: admissionTicket,
           reason: "Authenticate to reveal this account's viewing key.", completion: displayCompletion(completion))
      return true
    }
    if !accepted { custody.close(released: !hasCleanupFault); completion(.failure(.inactive)) }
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
      read(ticket: ticket, intent: .reviewScan(owner, profile), custody: custody, admissionTicket: admissionTicket,
           reason: "Authenticate to review a request for this account.") { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.reviewScan(let owner)): completion(.success(owner))
        case .success:
          self.latchCleanupFault()
          completion(.failure(.storage))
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
      read(ticket: ticket, intent: .addressVerify(input), custody: custody, admissionTicket: admissionTicket,
           reason: "Authenticate to verify this receiving address.") { result in
        switch result {
        case .failure(let failure): completion(.failure(failure))
        case .success(.address(let verified)): completion(.success(verified))
        case .success:
          self.latchCleanupFault(); completion(.failure(.storage))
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
      if case .read(.phrase) = operation.intent, failure == .storage { latchCleanupFault() }
      retire(operation, failure: failure)
    case .success(let response):
      operation.ready = nil
      operation.context?.invalidate()
      let callback = operation.completion
      operation.completion = nil
      let releaseImmediately: Bool
      switch response {
      case .created, .inventory: releaseImmediately = true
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

  private func retire(_ operation: Operation, failure: IOSVaultFailure?) {
    guard self.operation === operation else { return }
    lifetime.beginCleanup(operation.ticket)
    self.operation = nil
    operation.timer?.cancel()
    operation.context?.invalidate()
    if case .read(.phrase(let owner)) = operation.intent {
      retiringPhraseId = owner.id
      owner.conceal(failure ?? .cancelled)
    }
    operation.response?.closePresentation()
    operation.response = nil
    if case .success(let ready)? = operation.ready { ready.closePresentation() }
    operation.ready = nil
    let released = admission.transition { releaseNative(operation.intent) }
    let callback = operation.completion
    operation.completion = nil
    // Never wait for the C-ABI confirmation lock on the lifecycle/main thread.
    // The serial worker erases borrowed answers after in-flight derivation.
    worker.async {
      if case .create(_, let answers) = operation.intent { answers.erase() }
      if case .read(.sign(let lease)) = operation.intent { lease.close() }
      if case .read(.addressVerify(let input)) = operation.intent { input.close() }
      if case .read(.phrase(let owner)) = operation.intent { owner.close() }
      let exactReleased: Bool
      if case .read(.reviewScan(let owner, _)) = operation.intent { exactReleased = owner.close() }
      else { exactReleased = true }
      let verifiedRelease = exactReleased && released
      DispatchQueue.main.async {
        self.lifetime.finishCleanup(released: verifiedRelease)
        operation.custody.close(released: verifiedRelease && !self.hasCleanupFault)
        if case .read(.phrase(let owner)) = operation.intent, self.retiringPhraseId == owner.id { self.retiringPhraseId = nil }
        self.notifyCleanupWaiters()
        if let failure { callback?(.failure(self.hasCleanupFault ? .storage : failure)) }
      }
    }
  }

  private func releaseNative(_ intent: Intent) -> Bool {
    switch intent {
    case .inspect: return true
    case .create(let token, _): _ = sessions.abortDraft(token)
    case .read(.sign(let lease)):
      // The accepted nonzero lease has exact provenance. InvalidLease proves
      // it is absent, including renderer cleanup or a newer owner; never reset.
      return lease.withToken { [UInt32(0), 5, 6].contains(sessions.abortSigning($0)) } ?? false
    case .read(.phrase(let owner)):
      return owner.withHandle { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    case .read(.exportAccount): break
    case .read(.reviewScan): return true
    case .read(.addressVerify(let input)):
      return input.withToken { [UInt32(0), 2, 5].contains(sessions.cancelHandle($0)) } ?? false
    }
    // One verified reset releases both the exact custody operation and any
    // generic review/scan state, including an export with no signing lease.
    return sessions.reset()
  }

  private func displayCompletion(_ completion: @escaping Completion) -> NativeCompletion {
    { result in
      switch result {
      case .failure(let failure): completion(.failure(failure))
      case .success(.created): completion(.success(nil))
      case .success(.display(let buffer)): completion(.success(buffer))
      case .success(.reviewScan), .success(.address), .success(.phrase), .success(.inventory):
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
