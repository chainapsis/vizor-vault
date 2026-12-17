import Foundation

final class IOSVaultAddressScan {
  struct Adoption { let handle: String }
  private enum Phase { case preparing, scanning, completing, stoppingCamera, candidate, authorizing, presenting, retiring }
  private final class Operation {
    let id: String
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
    init(id: String, storageOwner: IOSVaultStorageGate.Owner,
         network: IOSVaultNetwork, ticket: UInt64?) {
      self.id = id; self.storageOwner = storageOwner; self.network = network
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
  private let beginNative: () -> VaultNativeLeaseResult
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
       beginNative: @escaping () -> VaultNativeLeaseResult, registerCamera: @escaping (String) -> Bool,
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
    guard begin.status == 0, nonzero else {
      let mapped = VaultNativeStatusTable.scanBeginFailure(begin.status)
      if mapped == .storage || nonzero { work.fault() }
      let failure: IOSVaultFailure = hasCleanupFault ? .storage : mapped
      root.close(); completion(.failure(failure)); return
    }
    let current = Operation(id: id, storageOwner: root, network: .selected, ticket: nil)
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
    completion(.success(Adoption(handle: current.alias!)))
  }

  func adoptUnified(
    id: String,
    native: VaultNativeLeaseResult,
    storageOwner: IOSVaultStorageGate.Owner,
    candidate: IOSUnifiedFrozenFrame,
    stopped: IOSUnifiedCaptureStop,
    network: IOSVaultNetwork,
    bindCapture: (String) -> Bool
  ) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = withUnsafeBytes(of: native.lease) { $0.contains { $0 != 0 } }
    guard native.status == 0, nonzero else {
      let failure = VaultNativeStatusTable.vaultBeginRejectionFailure(native.status)
      if nonzero { _ = cancelled(native.lease) }
      if nonzero || failure == nil { latch(storageOwner) }
      return .failure(work.faulted ? .storage : (failure ?? .storage))
    }
    guard var bytes = candidate.copy(), (1...512).contains(bytes.count),
          bytes.allSatisfy({ (0x21...0x7e).contains($0) }), network == .selected else {
      if !cancelled(native.lease) { latch(storageOwner) }
      return .failure(work.faulted ? .storage : .native)
    }
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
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
      id: id, storageOwner: storageOwner, network: network, ticket: nil)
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
      "version": 1, "id": id, "handle": alias,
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
      if let failure = classified.terminalFailure { retire(current, reason: failure) }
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
    guard let actionDeadline = IOSProtectedAction.deadline(now: now()) else {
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
          // only until this owner retires or is hidden.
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
    retire(current, reason: .cancelled)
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
  private func cancelled(_ token: VaultNativeToken) -> Bool { VaultNativeStatusTable.releasedStatuses.contains(cancelNative(token)) }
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
