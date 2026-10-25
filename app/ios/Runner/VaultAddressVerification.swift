import Foundation

final class IOSAddressBytes {
  private let lock = NSLock()
  private var value: [UInt8]
  init(_ bytes: UnsafeBufferPointer<UInt8>) { value = Array(bytes) }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock(); defer { lock.unlock() }
    guard !value.isEmpty else { return nil }
    return value.withUnsafeBufferPointer(body)
  }
  func close() {
    lock.lock(); defer { lock.unlock() }
    value.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    value.removeAll(keepingCapacity: false)
  }
  deinit { close() }
}

final class IOSAddressVerificationInput {
  private let lock = NSLock()
  private var handle: VaultNativeToken
  private var closed = false
  private let candidate: IOSAddressBytes
  init(_ handle: VaultNativeToken, _ candidate: UnsafeBufferPointer<UInt8>) {
    self.handle = handle; self.candidate = IOSAddressBytes(candidate)
  }
  func withToken<T>(_ body: (VaultNativeToken) -> T) -> T? {
    lock.lock()
    if closed { lock.unlock(); return nil }
    var copy = handle
    lock.unlock()
    defer { withUnsafeMutableBytes(of: &copy) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    return body(copy)
  }
  func withInputs<T>(_ body: (VaultNativeToken, UnsafeBufferPointer<UInt8>) -> T) -> T? {
    withToken { token in candidate.withBytes { body(token, $0) } } ?? nil
  }
  // Call only after the protected serial worker has drained.
  func close() {
    lock.lock(); closed = true
    withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    candidate.close()
  }
  deinit { close() }
}

final class IOSAddressVerificationResult {
  private let ownership: UInt32
  private let address: IOSAddressBytes
  private init(_ ownership: UInt32, _ address: UnsafeBufferPointer<UInt8>) {
    self.ownership = ownership; self.address = IOSAddressBytes(address)
  }
  static func accept(_ result: inout VaultAddressVerificationResult, expected: UnsafeBufferPointer<UInt8>) -> Result<IOSAddressVerificationResult, IOSVaultFailure> {
    let status = result.status, ownership = result.ownership, count = result.address_len
    return withUnsafeBytes(of: &result.canonical_address) { bytes in
      guard status == 0 else {
        guard [UInt32(1), 2, 4, 5, 9, 14, 15].contains(status), ownership == 0,
              count == 0, bytes.allSatisfy({ $0 == 0 }) else { return .failure(.storage) }
        if status == 14 || status == 15 { return .failure(.unavailable) }
        return .failure(status == 5 ? .expired : (status == 4 ? .busy : .native))
      }
      guard [UInt32(1), 2, 3].contains(ownership), (1...128).contains(count),
            Int(count) == expected.count,
            bytes.prefix(expected.count).elementsEqual(expected),
            bytes.dropFirst(expected.count).allSatisfy({ $0 == 0 }) else { return .failure(.storage) }
      return .success(IOSAddressVerificationResult(ownership, expected))
    }
  }
  func copy() -> IOSAddressVerificationResult? { address.withBytes { IOSAddressVerificationResult(ownership, $0) } }
  func presentation(handle: String) -> [String: Any]? {
    let network: String
    switch vault_signer_network() {
    case 1: network = "mainnet"
    case 2: network = "testnet"
    default: return nil
    }
    return address.withBytes { bytes in
      ["handle": handle, "network": network, "accountIndex": 0,
       "ownership": ownership == 1 ? "external" : (ownership == 2 ? "internal" : "notOwned"),
       "address": String(decoding: bytes, as: UTF8.self)]
    }
  }
  func close() { address.close() }
  deinit { close() }
}

final class IOSVaultAddressScan {
  struct Adoption { let handle: String; let lifetime: IOSQrLifetime }
  private enum Phase { case preparing, scanning, completing, stoppingCamera, candidate, authorizing, presenting, retiring }
  private final class Operation {
    let id: String
    let lifetime: IOSQrLifetime
    let storageOwner: IOSVaultStorageGate.Owner
    var phase = Phase.preparing
    var handle: VaultNativeToken?
    var hex: String?
    var candidate: IOSAddressBytes?
    var result: IOSAddressVerificationResult?
    var timer: DispatchWorkItem?
    var completion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var cleanup: Result<Void, IOSVaultFailure>?
    var waiters: [(Result<Bool, IOSVaultFailure>) -> Void] = []
    init(id: String, lifetime: IOSQrLifetime, storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.lifetime = lifetime; self.storageOwner = storageOwner
    }
    func clearHandle() {
      withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      handle = nil; hex = nil
    }
  }
  private let coordinator: IOSVaultCoordinator
  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let cameraOccupied: () -> Bool
  private let beginNative: () -> VaultQrLifetimeLeaseResult
  private let registerCamera: (String) -> Bool
  private let clearCamera: (String) -> Void
  private let cancelNative: (VaultNativeToken) -> UInt32
  private let revoke: (String) -> Void
  private var operation: Operation?
  private var cleanupFault = false
  var hasOwner: Bool { operation != nil }
  var hasCleanupFault: Bool { cleanupFault || coordinator.hasCleanupFault }
  var requiresPrivacyCover: Bool { hasCleanupFault || operation?.phase == .retiring }

  init(coordinator: IOSVaultCoordinator, now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, cameraOccupied: @escaping () -> Bool,
       beginNative: @escaping () -> VaultQrLifetimeLeaseResult, registerCamera: @escaping (String) -> Bool,
       clearCamera: @escaping (String) -> Void, cancelNative: @escaping (VaultNativeToken) -> UInt32,
       revoke: @escaping (String) -> Void) {
    self.coordinator = coordinator; self.now = now; self.foreground = foreground; self.cameraOccupied = cameraOccupied
    self.beginNative = beginNative; self.registerCamera = registerCamera; self.clearCamera = clearCamera
    self.cancelNative = cancelNative; self.revoke = revoke
  }

  func start(id: String, completion: @escaping (Result<Adoption, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { completion(.failure(.storage)); return }
    guard !hasOwner, !coordinator.isBusy, !cameraOccupied() else { completion(.failure(.busy)); return }
    guard foreground() else { completion(.failure(.inactive)); return }
    let root: IOSVaultStorageGate.Owner
    do { root = try coordinator.storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var begin = beginNative()
    defer { withUnsafeMutableBytes(of: &begin) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let nonzero = withUnsafeBytes(of: begin.lease) { $0.contains(where: { $0 != 0 }) }
    guard begin.status == 0, nonzero,
          let qrLifetime = IOSQrLifetime.capture(
            kind: begin.lifetime_kind, remainingMs: begin.remaining_ms, now: now()) else {
      if ![UInt32(4), 7].contains(begin.status) || nonzero { cleanupFault = true }
      let failure: IOSVaultFailure = hasCleanupFault ? .storage : (begin.status == 4 ? .busy : .unavailable)
      root.close(); completion(.failure(failure)); return
    }
    let current = Operation(id: id, lifetime: qrLifetime, storageOwner: root)
    operation = current
    scheduleExpiry(current)
    current.handle = begin.lease
    current.hex = withUnsafeBytes(of: begin.lease) { $0.map { String(format: "%02x", $0) }.joined() }
    if let failure = activeFailure(current) { retire(current, reason: failure); completion(.failure(failure)); return }
    guard registerCamera(current.hex!) else { retire(current, reason: .native); completion(.failure(.native)); return }
    guard operation === current, current.phase == .preparing else { completion(.failure(.cancelled)); return }
    if let failure = activeFailure(current) { retire(current, reason: failure); completion(.failure(failure)); return }
    current.phase = .scanning
    completion(.success(Adoption(handle: current.hex!, lifetime: qrLifetime)))
  }

  func adoptUnified(
    id: String,
    native: VaultQrLifetimeLeaseResult,
    originalLifetime: IOSQrLifetime,
    storageOwner: IOSVaultStorageGate.Owner,
    candidate: IOSUnifiedFrozenFrame,
    stopped: IOSUnifiedCaptureStop
  ) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = withUnsafeBytes(of: native.lease) { $0.contains { $0 != 0 } }
    guard native.status == 0, nonzero,
          let observed = IOSQrLifetime.capture(
            kind: native.lifetime_kind, remainingMs: native.remaining_ms, now: now()),
          let lifetime = originalLifetime.tightened(with: observed),
          var bytes = candidate.copy(), (1...128).contains(bytes.count),
          bytes.allSatisfy({ $0 < 128 }) else {
      if native.status == 9 { cleanupFault = true; storageOwner.block() }
      if nonzero, ![UInt32(0), 2, 5].contains(cancelNative(native.lease)) {
        cleanupFault = true; storageOwner.block()
      }
      return .failure(cleanupFault ? .storage : (native.status == 5 ? .expired : .native))
    }
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard let channelLifetime = lifetime.channelValue(now: now()) else {
      if ![UInt32(0), 2, 5].contains(cancelNative(native.lease)) {
        cleanupFault = true; storageOwner.block()
      }
      return .failure(cleanupFault ? .storage : .expired)
    }
    let alias = withUnsafeBytes(of: native.lease) {
      $0.map { String(format: "%02x", $0) }.joined()
    }
    guard !hasCleanupFault, !hasOwner, !coordinator.isBusy,
          storageOwner.isCurrent, foreground(), alias != stopped.handle,
          stopped.claim(selectedHandle: alias) else {
      if ![UInt32(0), 2, 5].contains(cancelNative(native.lease)) {
        cleanupFault = true; storageOwner.block()
      }
      return .failure(cleanupFault ? .storage : .cancelled)
    }
    let current = Operation(
      id: id, lifetime: lifetime, storageOwner: storageOwner)
    current.handle = native.lease
    current.hex = alias
    current.candidate = bytes.withUnsafeBufferPointer { IOSAddressBytes($0) }
    current.phase = .candidate
    operation = current
    scheduleExpiry(current)
    return .success([
      "version": 1, "id": id, "handle": alias, "lifetime": channelLifetime,
    ])
  }
  func scanAlias(id: String) -> String? { operation?.id == id ? operation?.hex : nil }

  func isPresentationReady(id: String, handle: String) -> Bool {
    guard let current = operation, current.id == id, current.hex == handle,
          current.phase == .presenting, current.storageOwner.isCurrent else { return false }
    return activeFailure(current) == nil
  }

  func ownsHandle(_ handle: String) -> Bool { operation?.hex == handle }
  func storageOwner(for handle: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.hex == handle, current.phase != .retiring,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func allowsCamera(_ handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle, current.phase == .scanning else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    return true
  }
  func acceptCandidate(_ handle: String, text: String, completeCamera: () -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle, current.phase == .scanning else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    guard (1...128).contains(text.utf8.count), text.utf8.allSatisfy({ $0 < 128 }) else { return false }
    var bytes = Array(text.utf8)
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let status = bytes.withUnsafeBufferPointer { vault_address_validate_candidate($0.baseAddress, $0.count) }
    guard status == 0 else { if status != 1 { retire(current, reason: .native) }; return false }
    current.candidate = bytes.withUnsafeBufferPointer { IOSAddressBytes($0) }
    current.phase = .completing
    guard completeCamera() else { retire(current, reason: .native); return false }
    guard operation === current, current.phase == .completing else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    current.phase = .stoppingCamera
    return true
  }
  func cameraStopped(_ handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.hex == handle, current.phase == .stoppingCamera else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    current.phase = .candidate
    return true
  }
  func verify(id: String, completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { completion(.failure(.cancelled)); return }
    guard current.phase == .candidate, let handle = current.handle, let candidate = current.candidate else { completion(.failure(.busy)); return }
    current.completion = completion
    if let failure = activeFailure(current) { retire(current, reason: failure); return }
    current.phase = .authorizing
    guard let actionDeadline = current.lifetime.protectedActionDeadline(now: now()) else {
      retire(current, reason: .expired); return
    }
    coordinator.withStorageOwner(current.storageOwner) { coordinator.verifyAddress(handle: handle, candidate: candidate, deadline: actionDeadline) { verified in
      guard self.operation === current, current.phase == .authorizing else { return }
      switch verified {
      case .failure(let failure): self.retire(current, reason: failure)
      case .success(let result):
        guard let copy = result.copy() else { self.retire(current, reason: .native); return }
        current.result = copy
        if let failure = self.activeFailure(current) { self.retire(current, reason: failure); return }
        self.coordinator.discardResponse { cleanup in
          guard self.operation === current, current.phase == .authorizing else { return }
          if case .failure = cleanup { self.retire(current, reason: .storage); return }
          if let failure = self.activeFailure(current) { self.retire(current, reason: failure); return }
          // The protected coordinator releases its result; retain an owned copy
          // only until the original presentation expires or is hidden.
          guard let presentation = current.result?.presentation(handle: current.hex!) else { self.retire(current, reason: .native); return }
          current.candidate?.close(); current.candidate = nil
          current.phase = .presenting
          let callback = current.completion; current.completion = nil
          callback?(.success(presentation))
        }
      }
    } }
  }
  @discardableResult func cancel(id: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    retire(current, reason: .cancelled); return true
  }
  func cancelHandle(_ handle: String) { precondition(Thread.isMainThread); if let current = operation, current.hex == handle { retire(current, reason: .cancelled) } }
  func interrupt(protectedReadHandoff: Bool = false) {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    if current.phase == .authorizing, protectedReadHandoff,
       current.lifetime.failure(now: now()) == nil { return }
    retire(current, reason: current.lifetime.failure(now: now()) ?? .cancelled)
  }
  func acknowledgeHidden(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { completion(hasCleanupFault ? .failure(.storage) : .success(false)); return }
    guard current.phase == .retiring else { completion(.failure(.busy)); return }
    current.waiters.append(completion); finishAcknowledged(current)
  }
  private func activeFailure(_ current: Operation) -> IOSVaultFailure? {
    if hasCleanupFault { return .storage }
    if !current.storageOwner.isCurrent { return .cancelled }
    if let failure = current.lifetime.failure(now: now()) { return failure }
    return foreground() ? nil : .cancelled
  }
  private func scheduleExpiry(_ current: Operation) {
    guard case .timed(let deadline) = current.lifetime else { return }
    let timer = DispatchWorkItem { [weak self, weak current] in
      guard let self, let current, self.operation === current else { return }
      self.retire(current, reason: .expired)
    }
    current.timer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now()), execute: timer)
  }
  private func retire(_ current: Operation, reason: IOSVaultFailure) {
    guard operation === current, current.phase != .retiring else { return }
    current.phase = .retiring
    if reason == .storage { cleanupFault = true; current.storageOwner.block() }
    current.timer?.cancel()
    current.result?.close(); current.result = nil
    revoke(current.id)
    if let hex = current.hex { clearCamera(hex) }
    if let token = current.handle, ![UInt32(0), 2, 5].contains(cancelNative(token)) {
      cleanupFault = true; current.storageOwner.block()
    }
    coordinator.cancel { cleanup in
      if case .failure = cleanup { self.cleanupFault = true; current.storageOwner.block() }
      current.clearHandle()
      current.candidate?.close(); current.candidate = nil
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
      let callback = current.completion; current.completion = nil
      callback?(.failure(self.hasCleanupFault ? .storage : reason))
      self.finishAcknowledged(current)
    }
  }
  private func finishAcknowledged(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup, !current.waiters.isEmpty else { return }
    operation = nil
    if case .failure = cleanup { current.storageOwner.block() }
    let callbacks = current.waiters; current.waiters.removeAll()
    callbacks.forEach { $0(cleanup.map { true }) }
    current.storageOwner.close()
  }
}
