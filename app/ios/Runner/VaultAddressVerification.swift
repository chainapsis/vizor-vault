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
  let expectedNetwork: UInt32
  init(_ handle: VaultNativeToken, _ candidate: UnsafeBufferPointer<UInt8>, expectedNetwork: UInt32) {
    self.handle = handle; self.candidate = IOSAddressBytes(candidate); self.expectedNetwork = expectedNetwork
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

struct IOSAddressClassification: Equatable {
  let status: UInt32
  let category: UInt32
  let detectedNetwork: UInt32
  let addressKind: UInt32
  let receiverMask: UInt32

  static func classify(_ bytes: UnsafeBufferPointer<UInt8>) -> IOSAddressClassification? {
    var native = vault_address_classify_candidate(bytes.baseAddress, bytes.count)
    defer { withUnsafeMutableBytes(of: &native) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard let result = accept(status: native.status, category: native.category,
                              detectedNetwork: native.detected_network, addressKind: native.address_kind,
                              receiverMask: native.receiver_mask),
          result.accepts(candidateLength: bytes.count) else { return nil }
    return result
  }

  static func accept(status: UInt32, category: UInt32, detectedNetwork: UInt32,
                     addressKind: UInt32, receiverMask: UInt32) -> IOSAddressClassification? {
    if status != 0 {
      guard [UInt32(1), 7, 9, 13].contains(status), category == 0,
            detectedNetwork == 0, addressKind == 0, receiverMask == 0 else { return nil }
      return IOSAddressClassification(status: status, category: 0, detectedNetwork: 0,
                                      addressKind: 0, receiverMask: 0)
    }
    guard (1...4).contains(category) else { return nil }
    if category >= 3 {
      guard detectedNetwork == 0, addressKind == 0, receiverMask == 0 else { return nil }
    } else {
      guard (1...3).contains(detectedNetwork), legalAddressKindMask(addressKind, receiverMask),
            category != 2 || addressKind == 1 else { return nil }
    }
    return IOSAddressClassification(status: status, category: category,
                                    detectedNetwork: detectedNetwork, addressKind: addressKind,
                                    receiverMask: receiverMask)
  }

  func accepts(candidateLength: Int) -> Bool {
    if status != 0 { return true }
    guard (1...4096).contains(candidateLength) else { return false }
    return category == 1 ? candidateLength <= 512 : category != 2 || candidateLength > 512
  }
}

final class IOSAddressVerificationResult {
  private let verdict: UInt32
  private let addressKind: UInt32
  private let activeNetwork: UInt32
  private let detectedNetwork: UInt32
  private let receiverMask: UInt32
  private let orchardState: UInt32
  private let saplingState: UInt32
  private let transparentState: UInt32
  private let unsupportedMask: UInt32
  private let searchLimit: UInt32
  private let address: IOSAddressBytes
  private init(_ values: [UInt32], _ address: UnsafeBufferPointer<UInt8>) {
    verdict = values[0]; addressKind = values[1]; activeNetwork = values[2]
    detectedNetwork = values[3]; receiverMask = values[4]; orchardState = values[5]
    saplingState = values[6]; transparentState = values[7]
    unsupportedMask = values[8]; searchLimit = values[9]
    self.address = IOSAddressBytes(address)
  }
  static func accept(_ result: inout VaultAddressVerificationResult,
                     expected: UnsafeBufferPointer<UInt8>, expectedNetwork: UInt32) -> Result<IOSAddressVerificationResult, IOSVaultFailure> {
    let values = [result.verdict, result.address_kind, result.active_network, result.detected_network,
                  result.receiver_mask, result.orchard_state, result.sapling_state, result.transparent_state,
                  result.unsupported_mask, result.search_limit]
    let status = result.status, count = result.address_len
    return withUnsafeBytes(of: &result.original_address) { bytes in
      guard status == 0 else {
        guard [UInt32(1), 2, 4, 5, 7, 9, 14, 15].contains(status),
              values.allSatisfy({ $0 == 0 }), count == 0,
              bytes.allSatisfy({ $0 == 0 }) else { return .failure(.storage) }
        if [UInt32(7), 14, 15].contains(status) { return .failure(.unavailable) }
        return .failure(status == 5 ? .expired : (status == 4 ? .busy : .native))
      }
      guard validateVerification(values, expectedNetwork: expectedNetwork), (1...512).contains(count),
            Int(count) == expected.count,
            expected.allSatisfy({ (0x21...0x7e).contains($0) }),
            bytes.prefix(expected.count).elementsEqual(expected),
            bytes.dropFirst(expected.count).allSatisfy({ $0 == 0 }) else { return .failure(.storage) }
      return .success(IOSAddressVerificationResult(values, expected))
    }
  }
  func copy() -> IOSAddressVerificationResult? {
    let values = [verdict, addressKind, activeNetwork, detectedNetwork, receiverMask,
                  orchardState, saplingState, transparentState, unsupportedMask, searchLimit]
    return address.withBytes { IOSAddressVerificationResult(values, $0) }
  }
  func presentation(handle: String) -> [String: Any]? {
    let verdicts = [1: "ownedReceive", 2: "ownedChange", 3: "ownedMixed", 4: "foreign",
                    5: "inconclusive", 6: "partial", 7: "mixedMismatch", 8: "unsupported",
                    9: "wrongNetwork", 10: "unavailableNetwork"]
    let kinds = [1: "UA", 2: "P2PKH", 3: "P2SH", 4: "TEX", 5: "Sapling", 6: "Sprout"]
    let networks = [1: "mainnet", 2: "testnet", 3: "regtest"]
    let states = [0: "absent", 1: "ownedReceive", 2: "ownedChange", 3: "foreign",
                  4: "notFoundInWindow", 5: "notChecked"]
    guard let verdictName = verdicts[Int(verdict)], let kind = kinds[Int(addressKind)],
          let active = networks[Int(activeNetwork)], let detected = networks[Int(detectedNetwork)],
          let orchard = states[Int(orchardState)], let sapling = states[Int(saplingState)],
          let transparent = states[Int(transparentState)] else { return nil }
    return address.withBytes { bytes in
      ["handle": handle, "accountIndex": 0, "verdict": verdictName,
       "addressKind": kind, "activeNetwork": active, "detectedNetwork": detected,
       "receiverMask": Int(receiverMask), "orchardState": orchard,
       "saplingState": sapling, "transparentState": transparent,
       "unsupportedMask": Int(unsupportedMask),
       "searchLimit": Int(searchLimit),
       "address": String(decoding: bytes, as: UTF8.self)]
    }
  }
  func close() { address.close() }
  deinit { close() }
}

private func legalAddressKindMask(_ kind: UInt32, _ mask: UInt32) -> Bool {
  switch kind {
  case 1: return (1...0x1f).contains(mask) && mask & 0x15 != 0 && mask & 0x0a != 0x0a
  case 2, 4: return mask == 2
  case 3: return mask == 8
  case 5: return mask == 4
  case 6: return mask == 16
  default: return false
  }
}

private func validateVerification(_ values: [UInt32], expectedNetwork: UInt32) -> Bool {
  guard values.count == 10 else { return false }
  let verdict = values[0], kind = values[1], active = values[2], detected = values[3]
  let receivers = values[4], orchard = values[5], sapling = values[6], transparent = values[7]
  let unsupported = values[8], limit = values[9]
  guard (1...10).contains(verdict), (1...6).contains(kind), (1...2).contains(active),
        (1...3).contains(detected), active == expectedNetwork, (1...0x1f).contains(receivers),
        unsupported == receivers & 0x18, orchard <= 5, sapling <= 5, transparent <= 5,
        legalAddressKindMask(kind, receivers) else { return false }
  let hasO = receivers & 1 != 0, hasS = receivers & 4 != 0, hasT = receivers & 2 != 0
  guard hasO != (orchard == 0), orchard != 4, hasS != (sapling == 0), sapling != 4,
        hasT != (transparent == 0), transparent != 3 else { return false }
  if detected == 3 || detected != active {
    return verdict == (detected == 3 ? 10 : 9) && orchard == (hasO ? 5 : 0) &&
      sapling == (hasS ? 5 : 0) && transparent == (hasT ? 5 : 0) && limit == 0
  }
  guard (!hasO || (1...3).contains(orchard)), (!hasS || (1...3).contains(sapling)),
        (!hasT || [UInt32(1), 2, 4].contains(transparent)),
        hasT ? limit == 256 : limit == 0 else { return false }
  let states = [hasO ? orchard : nil, hasS ? sapling : nil, hasT ? transparent : nil].compactMap { $0 }
  let reduced: UInt32
  if unsupported == 0 && states.allSatisfy({ $0 == 1 || $0 == 2 }) {
    reduced = states.allSatisfy({ $0 == 1 }) ? 1 : (states.allSatisfy({ $0 == 2 }) ? 2 : 3)
  } else if hasO && orchard == 3 || hasS && sapling == 3 {
    reduced = receivers == 1 || receivers == 4 ? 4 : 7
  }
  else if unsupported != 0 && states.contains(where: { $0 == 1 || $0 == 2 }) { reduced = 6 }
  else if !hasO && !hasS && !hasT { reduced = 8 }
  else { reduced = 5 }
  return verdict == reduced
}

final class IOSVaultAddressScan {
  struct Adoption { let handle: String; let lifetime: IOSQrLifetime }
  private enum Phase { case preparing, scanning, completing, stoppingCamera, candidate, authorizing, presenting, retiring }
  private final class Operation {
    let id: String
    let lifetime: IOSQrLifetime
    let storageOwner: IOSVaultStorageGate.Owner
    let network: IOSVaultNetwork
    var ticket: UInt64?
    var standaloneWork: IOSPrivateWorkRegistration?
    var parentWork: IOSPrivateWorkRegistration?
    private var protected = false
    func protect(_ action: () -> Void) {
      guard !protected else { return }
      protected = true
      action()
    }
    var phase = Phase.preparing
    var handle: VaultNativeToken?
    var alias: String?
    var candidate: IOSAddressBytes?
    var result: IOSAddressVerificationResult?
    var completion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var cleanup: Result<Void, IOSVaultFailure>?
    var terminal: (() -> Void)?
    var waiters: [(Result<Bool, IOSVaultFailure>) -> Void] = []
    init(id: String, lifetime: IOSQrLifetime, storageOwner: IOSVaultStorageGate.Owner,
         network: IOSVaultNetwork, ticket: UInt64?) {
      self.id = id; self.lifetime = lifetime; self.storageOwner = storageOwner; self.network = network
      self.ticket = ticket
    }
    func clearHandle() {
      withUnsafeMutableBytes(of: &handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      handle = nil
    }
  }
  private let coordinator: IOSVaultCoordinator
  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let cameraOccupied: () -> Bool
  private let beginNative: () -> VaultQrLifetimeLeaseResult
  private let makeAlias: () -> String?
  private let registerCamera: (String) -> Bool
  private let clearCamera: (String) -> Void
  private let cancelNative: (VaultNativeToken) -> UInt32
  private let revoke: (String) -> Void
  private let protect: () -> Void
  private let work: IOSPrivateWork
  private let workEffects: IOSPrivateWorkEffects
  private var operation: Operation?
  var hasOwner: Bool { operation != nil }
  var hasCleanupFault: Bool { work.faulted || coordinator.hasCleanupFault }
  var requiresPrivacyCover: Bool { hasCleanupFault || operation?.phase == .retiring }

  init(coordinator: IOSVaultCoordinator, now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, cameraOccupied: @escaping () -> Bool,
       beginNative: @escaping () -> VaultQrLifetimeLeaseResult, registerCamera: @escaping (String) -> Bool,
       clearCamera: @escaping (String) -> Void, cancelNative: @escaping (VaultNativeToken) -> UInt32,
       revoke: @escaping (String) -> Void, protect: @escaping () -> Void, work: IOSPrivateWork,
       workEffects: IOSPrivateWorkEffects,
       makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias) {
    self.coordinator = coordinator; self.now = now; self.foreground = foreground; self.cameraOccupied = cameraOccupied
    self.beginNative = beginNative; self.registerCamera = registerCamera; self.clearCamera = clearCamera
    self.cancelNative = cancelNative; self.revoke = revoke; self.protect = protect
    self.work = work
    self.workEffects = workEffects
    self.makeAlias = makeAlias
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
      if ![UInt32(4), 7].contains(begin.status) || nonzero { work.fault() }
      let failure: IOSVaultFailure = hasCleanupFault ? .storage : (begin.status == 4 ? .busy : .unavailable)
      root.close(); completion(.failure(failure)); return
    }
    let current = Operation(id: id, lifetime: qrLifetime, storageOwner: root, network: .selected, ticket: nil)
    let registration = workEffects.begin(VAULT_WORK_ADDRESS_SCAN, using: work, retire: { [weak self, weak current] reason in
      guard let self, let current else { return }
      self.retire(current, reason: reason == .unknown ? .storage : .cancelled)
    })
    current.standaloneWork = registration; current.ticket = registration?.ticket
    root.privateWork = registration
    if let registration {
      root.whenDrained { [work, protect, coordinator] clean in
        let finish = {
          _ = registration.end(confirmed: clean)
          if work.faulted { coordinator.storageGate.block(); current.protect(protect) }
          let terminal = current.terminal; current.terminal = nil
          terminal?()
        }
        if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
      }
    }
    operation = current
    current.handle = begin.lease
    guard let alias = IOSUnifiedScanCommand.identity(makeAlias()) else {
      retire(current, reason: .native); completion(.failure(.native)); return
    }
    current.alias = alias
    if let failure = activeFailure(current) { retire(current, reason: failure); completion(.failure(failure)); return }
    guard registerCamera(current.alias!) else { retire(current, reason: .native); completion(.failure(.native)); return }
    guard operation === current, current.phase == .preparing else { completion(.failure(.cancelled)); return }
    if let failure = activeFailure(current) { retire(current, reason: failure); completion(.failure(failure)); return }
    current.phase = .scanning
    completion(.success(Adoption(handle: current.alias!, lifetime: qrLifetime)))
  }

  func adoptUnified(
    id: String,
    native: VaultQrLifetimeLeaseResult,
    originalLifetime: IOSQrLifetime,
    storageOwner: IOSVaultStorageGate.Owner,
    candidate: IOSUnifiedFrozenFrame,
    stopped: IOSUnifiedCaptureStop,
    network: IOSVaultNetwork,
    bindCapture: (String) -> Bool
  ) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = withUnsafeBytes(of: native.lease) { $0.contains { $0 != 0 } }
    guard native.status == 0, nonzero,
          let observed = IOSQrLifetime.capture(
            kind: native.lifetime_kind, remainingMs: native.remaining_ms, now: now()),
          let lifetime = originalLifetime.tightened(with: observed),
          var bytes = candidate.copy(), (1...512).contains(bytes.count),
          bytes.allSatisfy({ (0x21...0x7e).contains($0) }), network == .selected else {
      if native.status == 9 { latch(storageOwner) }
      if nonzero, !cancelled(native.lease) { latch(storageOwner) }
      return .failure(work.faulted ? .storage : (native.status == 5 ? .expired : .native))
    }
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard let channelLifetime = lifetime.channelValue(now: now()) else {
      if !cancelled(native.lease) { latch(storageOwner) }
      return .failure(work.faulted ? .storage : .expired)
    }
    guard let alias = IOSUnifiedScanCommand.identity(makeAlias()) else {
      if !cancelled(native.lease) { latch(storageOwner) }
      return .failure(work.faulted ? .storage : .native)
    }
    guard !hasCleanupFault, !hasOwner, !coordinator.isBusy,
          storageOwner.isCurrent, foreground(), alias != stopped.handle else {
      if !cancelled(native.lease) { latch(storageOwner) }
      return .failure(work.faulted ? .storage : .cancelled)
    }
    guard let parentWork = storageOwner.privateWork, parentWork.kind == VAULT_WORK_UNIFIED_SCAN,
          parentWork.live else {
      if !cancelled(native.lease) { latch(storageOwner) }
      return .failure(work.faulted ? .storage : .busy)
    }
    guard stopped.claim(selectedHandle: alias), bindCapture(alias) else {
      if !cancelled(native.lease) { latch(storageOwner) }
      if work.faulted { storageOwner.block() }
      return .failure(work.faulted ? .storage : .cancelled)
    }
    let current = Operation(
      id: id, lifetime: lifetime, storageOwner: storageOwner, network: network, ticket: nil)
    current.parentWork = parentWork
    current.handle = native.lease
    current.alias = alias
    current.candidate = bytes.withUnsafeBufferPointer { IOSAddressBytes($0) }
    current.phase = .candidate
    operation = current
    if let failure = activeFailure(current) {
      retire(current, reason: failure)
      return .failure(failure)
    }
    return .success([
      "version": 1, "id": id, "handle": alias, "lifetime": channelLifetime,
    ])
  }
  func isPresentationReady(id: String, handle: String) -> Bool {
    guard let current = operation, current.id == id, current.alias == handle,
          current.phase == .presenting, current.storageOwner.isCurrent else { return false }
    return activeFailure(current) == nil
  }

  func ownsHandle(_ handle: String) -> Bool { operation?.alias == handle }
  func storageOwner(for handle: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.alias == handle, current.phase != .retiring,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func allowsCamera(_ handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == handle, current.phase == .scanning else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    return true
  }
  func acceptCandidate(_ handle: String, text: String, completeCamera: () -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == handle, current.phase == .scanning else { return false }
    if let failure = activeFailure(current) { retire(current, reason: failure); return false }
    guard (1...512).contains(text.utf8.count), text.utf8.allSatisfy({ (0x21...0x7e).contains($0) }) else { return false }
    var bytes = Array(text.utf8)
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard let classified = bytes.withUnsafeBufferPointer({ IOSAddressClassification.classify($0) }) else {
      retire(current, reason: .storage); return false
    }
    guard classified.status == 0, classified.category == 1 else {
      if ![UInt32(0), 1].contains(classified.status) { retire(current, reason: .native) }
      return false
    }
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
    guard let current = operation, current.alias == handle, current.phase == .stoppingCamera else { return false }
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
    coordinator.withStorageOwner(current.storageOwner) {
      coordinator.verifyAddress(handle: handle, candidate: candidate, network: current.network, deadline: actionDeadline) { verified in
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
          guard let presentation = current.result?.presentation(handle: current.alias!) else { self.retire(current, reason: .native); return }
          current.candidate?.close(); current.candidate = nil
          current.phase = .presenting
          let callback = current.completion; current.completion = nil
          callback?(.success(presentation))
        }
      }
    } }
  }
  @discardableResult func cancel(id: String, userCancelled: Bool = false) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    retire(current, reason: .cancelled, userCancelled: userCancelled); return true
  }
  func cancelHandle(_ handle: String) { precondition(Thread.isMainThread); if let current = operation, current.alias == handle { retire(current, reason: .cancelled) } }
  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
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
    if let parent = current.parentWork { if !parent.live { return .cancelled } }
    else if let ticket = current.ticket {
      if work.retirement(ticket) != .live { return work.faulted ? .storage : .cancelled }
    } else { return .busy }
    if !current.storageOwner.isCurrent { return .cancelled }
    if let failure = current.lifetime.failure(now: now()) { return failure }
    return foreground() ? nil : .cancelled
  }

  private func retire(_ current: Operation, reason: IOSVaultFailure, userCancelled: Bool = false) {
    guard operation === current, current.phase != .retiring else { return }
    // A healthy foreground user cancel omits only the transient scene plate.
    let userCancellation = userCancelled && activeFailure(current) == nil
    current.phase = .retiring
    if reason == .storage { latch(current.storageOwner) }
    current.result?.close(); current.result = nil
    if !userCancellation { current.protect(protect) }
    revoke(current.id)
    if let hex = current.alias { clearCamera(hex) }
    if let token = current.handle, !cancelled(token) { latch(current.storageOwner) }
    // A cleanup fault after a skipped plate still protects immediately.
    let faultedBeforeCleanup = userCancellation && hasCleanupFault
    if faultedBeforeCleanup { current.protect(protect) }
    coordinator.cancel { cleanup in
      if case .failure = cleanup { self.latch(current.storageOwner) }
      current.clearHandle()
      current.candidate?.close(); current.candidate = nil
      if self.hasCleanupFault { current.storageOwner.block() }
      if userCancellation, !faultedBeforeCleanup, self.hasCleanupFault { current.protect(self.protect) }
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
      let callback = current.completion; current.completion = nil
      callback?(.failure(self.hasCleanupFault ? .storage : reason))
      self.finishAcknowledged(current)
    }
  }
  private func cancelled(_ token: VaultNativeToken) -> Bool { [UInt32(0), 2, 5].contains(cancelNative(token)) }
  func applyRetirements() {
    guard let current = operation, let ticket = current.ticket else { return }
    switch work.retirement(ticket) {
    case .live: break
    case .unknown: retire(current, reason: .storage)
    default: retire(current, reason: .cancelled)
    }
  }
  private func latch(_ owner: IOSVaultStorageGate.Owner) { work.fault(); owner.block() }
  private func finishAcknowledged(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup, !current.waiters.isEmpty else { return }
    operation = nil
    if case .failure = cleanup { current.storageOwner.block() }
    let callbacks = current.waiters; current.waiters.removeAll()
    let replyExclusion = current.storageOwner.retainTerminalReply()
    let finish = {
      defer { replyExclusion?.close() }
      if self.hasCleanupFault { current.protect(self.protect) }
      callbacks.forEach { $0(self.hasCleanupFault ? .failure(.storage) : cleanup.map { true }) }
    }
    // Standalone end and its reply follow the root's last actual child, even
    // when hidden acknowledgement precedes an in-flight worker's drain.
    if current.ticket != nil { current.terminal = finish }
    current.storageOwner.close()
    if current.ticket == nil { finish() }
  }
}
