import Foundation
import Flutter
import Security

/// A short-lived UTF-8 allocation owned by the app. UIKit and Foundation may
/// retain their own text copies; this type only guarantees erasure of the
/// allocation it owns.
final class IOSPassphraseUTF8 {
  private let pointer: UnsafeMutablePointer<UInt8>
  private let capacity: Int
  let count: Int
  private var closed = false

  init?(_ bytes: UnsafeBufferPointer<UInt8>) {
    guard bytes.count <= 256 else { return nil }
    capacity = max(1, bytes.count)
    count = bytes.count
    pointer = .allocate(capacity: capacity)
    pointer.initialize(repeating: 0, count: capacity)
    if let base = bytes.baseAddress, !bytes.isEmpty {
      pointer.update(from: base, count: bytes.count)
    }
  }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    guard !closed else { return nil }
    return body(UnsafeBufferPointer(start: pointer, count: count))
  }

  func close() {
    guard !closed else { return }
    closed = true
    _ = memset_s(pointer, capacity, 0, capacity)
  }

  deinit {
    close()
    pointer.deallocate()
  }
}

/// Owns exactly one pending passphrase-context token. A successful submit may
/// retry platform authentication under the same accepted token.
final class IOSPassphraseContextOwner {
  enum Phase { case input, submitted, prepared, closing, closed }
  let id: String
  private let lock = NSLock()
  private let cancelNative: (VaultNativeToken) -> UInt32
  private var token: VaultNativeToken
  private var phase: Phase = .input
  private var cancelDeadline: TimeInterval?
  private static let cleanupBudget: TimeInterval = 120
  private static let retryDelay: TimeInterval = 0.01

  init(
    id: String, token: inout VaultNativeToken,
    cancel: @escaping (VaultNativeToken) -> UInt32
  ) {
    self.id = id
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  func submit(
    first: UnsafeBufferPointer<UInt8>, confirmation: UnsafeBufferPointer<UInt8>,
    body: (VaultNativeToken, UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) -> UInt32
  ) -> UInt32? {
    lock.lock()
    guard phase == .input else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    let status = body(borrowed, first, confirmation)
    withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.lock()
    defer { lock.unlock() }
    guard phase == .input else { return nil }
    if status == 0 { phase = .submitted }
    return status
  }

  func prepare(_ body: (VaultNativeToken) -> UInt32) -> UInt32? {
    lock.lock()
    guard phase == .submitted else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    let status = body(borrowed)
    withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.lock()
    defer { lock.unlock() }
    guard phase == .submitted else { return nil }
    if status == 0 { phase = .prepared }
    return status
  }

  func withSubmittedToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    guard phase == .submitted else { lock.unlock(); return nil }
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(borrowed)
  }

  func commit(_ body: (VaultNativeToken) -> UInt32) -> Bool {
    lock.lock()
    guard phase == .prepared else { lock.unlock(); return false }
    var owned = token
    phase = .closed
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard body(owned) == 0 else {
      _ = cancelNative(owned)
      return false
    }
    return true
  }

  @discardableResult
  func cancel() -> Bool {
    lock.lock()
    guard phase != .closed else { lock.unlock(); return true }
    phase = .closing
    let deadline = cancelDeadline ?? (IOSMonotonicClock.now() + Self.cleanupBudget)
    cancelDeadline = deadline
    var borrowed = token
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    while true {
      let status = cancelNative(borrowed)
      switch status {
      case 0, 2, 15:
        lock.lock()
        // Concurrent stale-delivery and retirement cleanup can both drain the
        // same exact owner. Once either caller reaches a terminal native
        // result, the other terminal result confirms the same owner is gone.
        // Treat that already-closed state as idempotent success rather than
        // latching a storage cleanup fault.
        if phase == .closed { lock.unlock(); return true }
        guard phase == .closing else { lock.unlock(); return false }
        phase = .closed
        withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
        lock.unlock()
        return true
      case 4, 5:
        guard IOSMonotonicClock.now() < deadline else { return false }
        Thread.sleep(forTimeInterval: Self.retryDelay)
      default:
        return false
      }
    }
  }

  var canRetryAuthentication: Bool {
    lock.lock(); defer { lock.unlock() }
    return phase == .submitted
  }

  deinit {
    _ = cancel()
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }
}

enum IOSPassphraseContextKind: String { case base, passphrase, unavailable }

struct IOSWalletContext: Equatable {
  let kind: IOSPassphraseContextKind
  let generation: UInt64
  var fields: [String: Any] { ["kind": kind.rawValue, "generation": String(generation)] }
  func matches(_ value: Any?) -> Bool {
    guard let value = value as? [String: Any], value.count == 2 else { return false }
    return value["kind"] as? String == kind.rawValue && value["generation"] as? String == String(generation)
  }
  static func successorOwner(id: String, value: Any?) -> String? {
    guard let reply = value as? [String: Any], reply["version"] as? Int == 1,
          reply["id"] as? String == id, let owner = reply["ownerId"] as? String,
          IOSCredentialOperationOwner.validID(owner), owner.contains(where: { $0 != "0" }) else { return nil }
    let reviewed = reply["phase"] as? String == "reviewing" && ["reviewed", "replaced"].contains(reply["outcome"] as? String ?? "")
    let replay = reply["phase"] as? String == "response" && reply["outcome"] as? String == "replay"
    return reviewed || replay ? owner : nil
  }
}

/// Owns one Flutter input capability; the existing coordinator owns Rust state,
/// authentication, attempts, deadlines and verified custody cleanup.
final class IOSExtraWordInputOwner {
  typealias Reply = ([String: Any]) -> Void
  let id: String
  private let coordinator: IOSVaultCoordinator
  private let storageOwner: IOSVaultStorageGate.Owner
  private let finished: (Result<Void, IOSVaultFailure>) -> Void
  private var capability: IOSWalletBytes?
  private var terminal: [String: Any]?
  private var waiter: Reply?
  private var submissionReply: Reply?
  private var cancelling = false
  private var started = false
  private var retrying = false
  private var cancelWaiters: [Reply] = []
  private var cleanup: Result<Bool, IOSVaultFailure>?
  var hasWork: Bool { terminal == nil }

  init(id: String, coordinator: IOSVaultCoordinator, storageOwner: IOSVaultStorageGate.Owner,
       finished: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.id = id; self.coordinator = coordinator; self.storageOwner = storageOwner; self.finished = finished
  }

  static func failure(_ id: String, _ failure: IOSVaultFailure) -> [String: Any] {
    let code = failure.channelCode
    let allowed = ["vault_busy", "vault_inactive", "vault_cancelled", "vault_expired",
                   "vault_denied", "vault_unavailable", "vault_storage"]
    return ["version": 1, "id": id, "status": "failed",
            "code": allowed.contains(code) ? code : "vault_storage"]
  }

  func begin(_ reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    input("none", reply)
  }

  private func input(_ feedback: String, _ reply: @escaping Reply) {
    capability?.erase(); capability = nil
    let bytes = IOSWalletBytes(count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, 32, bytes.pointer) == errSecSuccess else {
      bytes.erase()
      close { _ in reply(Self.failure(self.id, .storage)) }
      return
    }
    capability = bytes
    // The channel encodes synchronously. The owner keeps this allocation alive
    // until submission/cancellation and erases it before accepting any input.
    reply(["version": 1, "id": id, "status": "input", "feedback": feedback,
      "token": FlutterStandardTypedData(bytes: Data(bytesNoCopy: bytes.pointer,
        count: 32, deallocator: .none))])
  }

  func submit(fields: [String: IOSCredentialWirePacket.Value],
              packet: IOSCredentialWirePacket, reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    guard terminal == nil, !cancelling, let capability else {
      reply(Self.failure(id, .cancelled)); return
    }
    let valid = packet.withInput(fields["token"]) { supplied -> Bool? in
      guard supplied.count == 32 else { return false }
      var difference: UInt8 = 0
      for index in 0..<32 { difference |= supplied[index] ^ capability.pointer[index] }
      return difference == 0
    } ?? false
    guard valid else { reply(Self.failure(id, .cancelled)); return }
    capability.erase(); self.capability = nil
    var first: IOSPassphraseUTF8?, confirmation: IOSPassphraseUTF8?
    _ = packet.withInput(fields["primary"]) { bytes -> Bool? in
      first = IOSPassphraseUTF8(bytes); return first != nil
    }
    _ = packet.withInput(fields["confirmation"]) { bytes -> Bool? in
      confirmation = IOSPassphraseUTF8(bytes); return confirmation != nil
    }
    guard let first, let confirmation else {
      first?.close(); confirmation?.close()
      close { _ in reply(Self.failure(self.id, .storage)) }
      return
    }
    defer { first.close(); confirmation.close() }
    submissionReply = reply
    // The input capability is untimed. Rust's bounded context starts only
    // when an admitted submission begins its protected work.
    started = true
    let failure = coordinator.withStorageOwner(storageOwner) {
      coordinator.beginPassphrase(id: id) { [weak self] result in
        guard let self else { return }
        if self.retrying, case .failure(.cancelled) = result { return }
        self.complete(result)
      }
    }
    if let failure { complete(.failure(failure)) }
    if terminal != nil { return }
    coordinator.submitPassphrase(id: id, first: first, confirmation: confirmation,
      submitted: { [weak self] in
        guard let self else { return }
        self.replyToSubmission(["version": 1, "id": self.id, "status": "accepted"])
      }) { [weak self] result in
      guard let self else { return }
      switch result {
      case .success:
        self.replyToSubmission(["version": 1, "id": self.id, "status": "accepted"])
      case .failure(let failure):
        if self.terminal == nil && !self.cancelling {
          switch failure {
          case .passphraseMismatch: self.retryInput("mismatch"); return
          case .invalidInput: self.retryInput("invalid"); return
          case .resourceLimit: self.retryInput("limit"); return
          case .cancelled, .denied, .unavailable:
            self.finishFailedAttempt(failure); return
          default: break
          }
        }
        self.replyToSubmission(Self.failure(self.id, failure))
      }
    }
  }

  private func replyToSubmission(_ fields: [String: Any]) {
    let reply = submissionReply; submissionReply = nil
    reply?(fields)
  }

  private func finishFailedAttempt(_ failure: IOSVaultFailure) {
    // Accepted submission already settled its channel reply. Drain the retained
    // attempt before settling awaitOpened; the coordinator's cancellation
    // callback must not replace this outcome or publish before verified cleanup.
    retrying = true
    coordinator.cancelPassphrase(id: id) { [weak self] result in
      guard let self else { return }
      self.retrying = false; self.started = false
      if case .failure = result { self.complete(.failure(.storage)) }
      else { self.complete(.failure(self.cancelling ? .cancelled : failure)) }
    }
  }

  private func retryInput(_ feedback: String) {
    retrying = true
    coordinator.cancelPassphrase(id: id) { [weak self] result in
      guard let self else { return }
      self.retrying = false; self.started = false
      if case .failure = result {
        self.complete(.failure(.storage))
      } else if self.cancelling || self.terminal != nil {
        self.complete(.failure(.cancelled))
      } else { self.input(feedback) { self.replyToSubmission($0) } }
    }
  }

  func awaitOpened(_ reply: @escaping Reply) {
    if let terminal { reply(terminal) }
    else if waiter != nil { reply(Self.failure(id, .busy)) }
    else { waiter = reply }
  }

  func close(_ reply: @escaping Reply = { _ in }) {
    precondition(Thread.isMainThread)
    capability?.erase(); capability = nil
    if let cleanup { reply(cleanupReply(cleanup)); return }
    if terminal != nil {
      reply(["version": 1, "id": id, "status": "absent"]); return
    }
    cancelWaiters.append(reply)
    guard !cancelling else { return }
    cancelling = true
    if !started {
      cleanup = .success(false)
      complete(.failure(.cancelled))
      let waiters = cancelWaiters; cancelWaiters.removeAll()
      waiters.forEach { $0(cleanupReply(.success(false))) }
      return
    }
    coordinator.cancelPassphrase(id: id) { [weak self] result in
      guard let self else { return }
      self.cleanup = result
      if case .failure = result { self.complete(.failure(.storage)) }
      let waiters = self.cancelWaiters; self.cancelWaiters.removeAll()
      waiters.forEach { $0(self.cleanupReply(result)) }
    }
  }

  private func cleanupReply(_ result: Result<Bool, IOSVaultFailure>) -> [String: Any] {
    switch result {
    case .success: return ["version": 1, "id": id, "status": "closed"]
    case .failure: return Self.failure(id, .storage)
    }
  }

  private func complete(_ result: Result<Void, IOSVaultFailure>) {
    guard terminal == nil else { return }
    capability?.erase(); capability = nil
    switch result {
    case .success:
      terminal = ["version": 1, "id": id, "status": "opened"]
      replyToSubmission(["version": 1, "id": id, "status": "accepted"])
    case .failure(.cancelled): terminal = ["version": 1, "id": id, "status": "cancelled"]
    case .failure(let failure): terminal = Self.failure(id, failure)
    }
    if case .failure(let failure) = result { replyToSubmission(Self.failure(id, failure)) }
    finished(result)
    let callback = waiter; waiter = nil
    if let terminal { callback?(terminal) }
  }

  deinit { capability?.erase() }
}

enum IOSPassphraseRequest {
  static func parsesStatus(_ arguments: Any?) -> Bool {
    guard let source = arguments as? [String: Any], Set(source.keys) == ["version"],
          let version = source["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: version.objCType)),
          version.int64Value == 1 else { return false }
    return true
  }
}
