import Darwin
import Foundation
import LocalAuthentication
import Security

enum IOSVaultFailure: Error, Equatable {
  case inactive, busy, cancelled, expired, denied, unavailable
  case alreadyExists, missing, corrupt, storage, native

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
}

private struct IOSSystemVaultKeychain: IOSVaultKeychain {
  func add(_ query: CFDictionary) -> OSStatus { SecItemAdd(query, nil) }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    var value: CFTypeRef?
    let status = SecItemCopyMatching(query, &value)
    return (status, value)
  }
}

enum IOSVaultQueries {
  static let payloadBytes = 80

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
}

/// Owns exactly one Rust allocation; secret buffers are freed and wiped by Rust.
private final class IOSNativeVaultBuffer {
  let status: UInt32
  private var allocation: SealMobileBuffer

  init(_ result: SealNativeFinishResult) {
    status = result.status
    allocation = result.response
  }

  deinit { seal_mobile_free(allocation) }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    guard status == 0, let pointer = allocation.data, allocation.len > 0 else { return nil }
    return body(UnsafeBufferPointer(start: pointer, count: allocation.len))
  }

  func publicResult() -> Result<Data?, IOSVaultFailure> {
    guard status == 0 else {
      return .failure(status == 1 ? .corrupt : (status == 5 ? .expired : .native))
    }
    guard let data = withBytes({ bytes -> Data? in
      guard bytes.count <= 70 * 1024 else { return nil }
      return Data(buffer: bytes)
    }) ?? nil else { return .failure(.native) }
    return .success(data)
  }
}

private enum IOSVaultReadIntent {
  case sign(SealNativeToken)
  case exportAccount
}

/// Only purpose-specific operations can use a protected item. No plaintext getter.
private final class IOSVaultStore {
  private let keychain: IOSVaultKeychain

  init() { keychain = IOSSystemVaultKeychain() }

  #if DEBUG
  init(testKeychain: IOSVaultKeychain) { keychain = testKeychain }
  #endif

  // Called inside the foreground commit gate. This context cannot present UI.
  func addConfirmed(_ buffer: IOSNativeVaultBuffer) -> Result<Data?, IOSVaultFailure> {
    guard buffer.status == 0 else { return .failure(buffer.status == 5 ? .expired : .native) }
    return autoreleasepool {
      buffer.withBytes { bytes -> Result<Data?, IOSVaultFailure> in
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
        return status == errSecSuccess ? .success(nil) : .failure(.keychain(status))
      } ?? .failure(.native)
    }
  }

  // The caller owns a fresh context, cancellation and the exact operation lifetime.
  // SecItemCopyMatching may block for authentication; never call under a gate lock.
  func useProtected(
    context: LAContext,
    intent: IOSVaultReadIntent,
    isCurrent: () -> Bool,
    beginRead: () -> Bool,
    endRead: () -> Void
  ) -> Result<Data?, IOSVaultFailure> {
    defer { context.invalidate() }
    guard isCurrent() else { return .failure(.cancelled) }
    return autoreleasepool {
      guard beginRead() else { return .failure(.cancelled) }
      let (status, object) = keychain.copy(IOSVaultQueries.retrieval(context: context))
      endRead()
      guard status == errSecSuccess else { return .failure(.keychain(status)) }
      guard isCurrent() else { return .failure(.cancelled) }
      guard let object, CFGetTypeID(object) == CFDataGetTypeID() else {
        return .failure(.corrupt)
      }
      // CFData is OS-managed. Borrow without a Swift seed array; its erasure is
      // outside our control. Rust clears its own copy before returning.
      let value = unsafeBitCast(object, to: CFData.self)
      guard CFDataGetLength(value) == IOSVaultQueries.payloadBytes,
            let pointer = CFDataGetBytePtr(value) else { return .failure(.corrupt) }
      let result: SealNativeFinishResult
      switch intent {
      case .sign(let lease):
        guard seal_native_status(lease) == 0 else { return .failure(.expired) }
        result = seal_native_finish(lease, pointer, IOSVaultQueries.payloadBytes)
      case .exportAccount:
        result = seal_vault_export(pointer, IOSVaultQueries.payloadBytes)
      }
      let buffer = IOSNativeVaultBuffer(result)
      guard isCurrent() else { return .failure(.cancelled) }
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
}

/// The only inactive transition allowed to retain intent is an expected protected
/// Keychain read. Background always invalidates it; delivery requires active UI.
final class IOSVaultLifetime {
  struct Ticket: Equatable {
    fileprivate let generation: UInt64
    fileprivate let id: UUID
  }

  private let lock = NSLock()
  private var generation: UInt64 = 0
  private var active = false
  private var pending: Ticket?
  private var authenticationHandoff = false

  var isBusy: Bool {
    lock.lock()
    defer { lock.unlock() }
    return pending != nil
  }

  func didBecomeActive() {
    lock.lock()
    active = true
    lock.unlock()
  }

  func reserve() -> Ticket? {
    lock.lock()
    defer { lock.unlock() }
    guard active, pending == nil else { return nil }
    let ticket = Ticket(generation: generation, id: UUID())
    pending = ticket
    authenticationHandoff = false
    return ticket
  }

  func willResignActive() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    active = false
    if pending != nil, authenticationHandoff { return true }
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
    return pending == ticket && generation == ticket.generation
  }

  func beginProtectedRead(_ ticket: Ticket) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard active, pending == ticket, generation == ticket.generation else { return false }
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
    guard active, pending == ticket, generation == ticket.generation else { return false }
    invalidateLocked()
    return true
  }

  // Only a noninteractive SecItemAdd commit runs under this lock. Authentication
  // and phrase derivation run outside it, allowing immediate cancellation.
  func commitIfActive<T>(_ ticket: Ticket, _ commit: () -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard active, pending == ticket, generation == ticket.generation else { return nil }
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

/// Native UI calls only these purpose-specific methods. No channel exposes this
/// coordinator, a Keychain context, confirmed plaintext or recovery answers.
final class IOSVaultCoordinator {
  typealias Completion = (Result<Data?, IOSVaultFailure>) -> Void

  private enum Intent {
    case create(SealNativeToken, IOSVaultAnswers)
    case read(IOSVaultReadIntent)
  }

  private final class Operation {
    let ticket: IOSVaultLifetime.Ticket
    let intent: Intent
    let context: LAContext?
    let completion: Completion
    var timer: DispatchWorkItem?
    var ready: Result<Data?, IOSVaultFailure>?
    var delivered = false

    init(
      ticket: IOSVaultLifetime.Ticket, intent: Intent,
      context: LAContext?, completion: @escaping Completion
    ) {
      self.ticket = ticket
      self.intent = intent
      self.context = context
      self.completion = completion
    }
  }

  private let lifetime = IOSVaultLifetime()
  private let admission: IOSRustAdmission
  private let store: IOSVaultStore
  private let worker = DispatchQueue(label: "com.chainapsis.seal.protected-vault")
  private var operation: Operation?

  init(admission: IOSRustAdmission) {
    self.admission = admission
    store = IOSVaultStore()
  }

  #if DEBUG
  private var beforeCreateCommit: (() -> Void)?

  init(
    testKeychain: IOSVaultKeychain, admission: IOSRustAdmission = IOSRustAdmission(),
    beforeCreateCommit: (() -> Void)? = nil
  ) {
    self.admission = admission
    self.beforeCreateCommit = beforeCreateCommit
    store = IOSVaultStore(testKeychain: testKeychain)
  }
  #endif

  var isBusy: Bool { lifetime.isBusy }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    lifetime.didBecomeActive()
    if let operation, let result = operation.ready {
      deliver(operation, result)
    }
  }

  @discardableResult
  func willResignActive() -> Bool {
    precondition(Thread.isMainThread)
    let handoff = lifetime.willResignActive()
    if !handoff { cancel() }
    return handoff
  }

  func didEnterBackground() {
    precondition(Thread.isMainThread)
    lifetime.didEnterBackground()
    cancel()
  }

  func cancel() {
    precondition(Thread.isMainThread)
    guard let operation else { return }
    self.operation = nil
    lifetime.cancel(operation.ticket)
    operation.timer?.cancel()
    operation.context?.invalidate()
    abort(operation.intent)
    if !operation.delivered { operation.completion(.failure(.cancelled)) }
  }

  func createConfirmedDraft(
    token: SealNativeToken, answers source: UnsafeRawBufferPointer,
    completion: @escaping Completion
  ) {
    precondition(Thread.isMainThread)
    guard operation == nil else { completion(.failure(.busy)); return }
    guard let answers = IOSVaultAnswers(source) else { completion(.failure(.corrupt)); return }
    let accepted: Operation? = admission.transition {
      guard let ticket = lifetime.reserve() else { return nil }
      let operation = Operation(
        ticket: ticket, intent: .create(token, answers), context: nil, completion: completion
      )
      start(operation, seconds: 300)
      return operation
    }
    guard let operation = accepted else { completion(.failure(.inactive)); return }
    let ticket = operation.ticket
    worker.async {
      guard self.lifetime.isCurrent(ticket) else { answers.erase(); return }
      let buffer = answers.confirm(token)
      #if DEBUG
      self.beforeCreateCommit?()
      #endif
      DispatchQueue.main.async {
        guard self.operation === operation else { return }
        let result = self.lifetime.commitIfActive(ticket) {
          self.store.addConfirmed(buffer)
        } ?? .failure(.cancelled)
        self.deliver(operation, result)
      }
    }
  }

  func finishSigning(binding: SealNativeBinding, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard operation == nil else { completion(.failure(.busy)); return }
    let failure: IOSVaultFailure? = admission.transition {
      guard let ticket = lifetime.reserve() else { return .inactive }
      let lease = seal_native_begin(binding)
      guard lease.status == 0 else {
        lifetime.cancel(ticket)
        return lease.status == 5 ? .expired : .native
      }
      read(
        ticket: ticket, intent: .sign(lease.lease),
        reason: "Authenticate to sign the reviewed transaction.", completion: completion
      )
      return nil
    }
    if let failure { completion(.failure(failure)) }
  }

  func exportAccount(completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard operation == nil else { completion(.failure(.busy)); return }
    let accepted = admission.transition {
      guard let ticket = lifetime.reserve() else { return false }
      read(
        ticket: ticket, intent: .exportAccount,
        reason: "Authenticate to reveal this account's viewing key.", completion: completion
      )
      return true
    }
    if !accepted { completion(.failure(.inactive)) }
  }

  func discardSigningResponse() {
    precondition(Thread.isMainThread)
    guard let operation, operation.delivered,
          case .read(.sign) = operation.intent else { return }
    cancel()
  }

  private func read(
    ticket: IOSVaultLifetime.Ticket, intent: IOSVaultReadIntent,
    reason: String, completion: @escaping Completion
  ) {
    let context = LAContext()
    context.touchIDAuthenticationAllowableReuseDuration = 0
    context.localizedReason = reason
    let operation = Operation(
      ticket: ticket, intent: .read(intent), context: context, completion: completion
    )
    start(operation, seconds: 120)
    worker.async {
      let result = self.store.useProtected(
        context: context, intent: intent,
        isCurrent: { self.lifetime.isCurrent(ticket) },
        beginRead: { self.lifetime.beginProtectedRead(ticket) },
        endRead: { self.lifetime.endProtectedRead(ticket) }
      )
      DispatchQueue.main.async {
        guard self.operation === operation else { return }
        operation.ready = result
        self.deliver(operation, result)
      }
    }
  }

  private func start(_ operation: Operation, seconds: Double) {
    self.operation = operation
    let timer = DispatchWorkItem { [weak self, weak operation] in
      guard let self, let operation, self.operation === operation else { return }
      self.operation = nil
      self.lifetime.cancel(operation.ticket)
      operation.context?.invalidate()
      self.abort(operation.intent)
      if !operation.delivered { operation.completion(.failure(.expired)) }
    }
    operation.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
  }

  private func deliver(_ operation: Operation, _ result: Result<Data?, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard self.operation === operation, !operation.delivered else { return }
    guard lifetime.isCurrent(operation.ticket) else { cancel(); return }
    // Expected authentication may briefly deactivate the scene. Retain only the
    // non-secret result until active; background cancels even a completed read.
    if case .success = result, case .read(.sign) = operation.intent {
      guard lifetime.commitIfActive(operation.ticket, { true }) == true else { return }
      operation.delivered = true
      operation.ready = nil
      operation.context?.invalidate()
      operation.completion(result)
      return
    }
    guard lifetime.finishIfActive(operation.ticket) else { return }
    self.operation = nil
    operation.timer?.cancel()
    operation.context?.invalidate()
    if case .failure = result { abort(operation.intent) }
    operation.completion(result)
  }

  private func abort(_ intent: Intent) {
    switch intent {
    case .create(let token, let answers):
      _ = seal_vault_abort(token)
      answers.erase()
    case .read(.sign(let lease)):
      _ = seal_native_abort(lease, 1)
    case .read(.exportAccount): break
    }
  }
}
