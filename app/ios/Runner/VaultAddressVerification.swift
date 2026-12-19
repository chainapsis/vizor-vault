import Foundation

/// Runs the address check Rust orders. Rust owns the phase, the candidate, the
/// deadline and what a close waits for. This keeps the storage root, the camera
/// alias, the shown result and the callers still owed an answer. Everything
/// here belongs to the main thread except the verify worker.
final class IOSVaultAddressScan {
  struct Adoption { let handle: String }
  enum CandidateReply: Equatable { case accepted, invalid, inactive }
  typealias Verified = (Result<[String: Any], IOSVaultFailure>) -> Void
  private final class Flow {
    let id: String
    let alias: String
    let root: IOSVaultStorageGate.Owner
    let work: IOSPrivateWorkRegistration
    var result: IOSAddressVerificationResult?
    var verified: Verified?
    var hidden: [(Result<Bool, IOSVaultFailure>) -> Void] = []
    /// Runs after the ticket of a standalone check ended.
    var ended: (() -> Void)?
    init(id: String, alias: String, root: IOSVaultStorageGate.Owner, work: IOSPrivateWorkRegistration) {
      self.id = id; self.alias = alias; self.root = root; self.work = work
    }
    var state: VaultFlowSnapshot { vault_flow_snapshot(work.ticket) }
  }
  private let storageGate: IOSVaultStorageGate
  private let lifecycle: IOSLifecycleDriver
  private let foreground: () -> Bool
  private let reportCameraHidden: (UInt64) -> Void
  private let revoke: (String) -> Void
  private let protect: () -> Void
  private let workEffects: IOSPrivateWorkEffects
  private let worker: DispatchQueue
  private let makeAlias: () -> String?
  private var flow: Flow?
  var hasOwner: Bool { flow != nil }
  var hasCleanupFault: Bool { vault_work_faults() != 0 }
  var requiresPrivacyCover: Bool { hasCleanupFault || flow.map { $0.state.phase >= VAULT_FLOW_CLOSING } == true }

  init(storageGate: IOSVaultStorageGate, lifecycle: IOSLifecycleDriver, foreground: @escaping () -> Bool,
       reportCameraHidden: @escaping (UInt64) -> Void = { _ in },
       revoke: @escaping (String) -> Void, protect: @escaping () -> Void, workEffects: IOSPrivateWorkEffects,
       worker: DispatchQueue = DispatchQueue(label: "com.keplr.vizor.vault.address", qos: .userInitiated),
       makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias) {
    self.storageGate = storageGate; self.lifecycle = lifecycle; self.foreground = foreground
    self.reportCameraHidden = reportCameraHidden
    self.revoke = revoke; self.protect = protect; self.workEffects = workEffects
    self.worker = worker; self.makeAlias = makeAlias
  }

  func start(id: String, completion: @escaping (Result<Adoption, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard flow == nil else { completion(.failure(.busy)); return }
    guard let alias = IOSUnifiedScanCommand.identity(makeAlias()) else { completion(.failure(.native)); return }
    let root: IOSVaultStorageGate.Owner
    do { root = try storageGate.reserveOwner() }
    catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    var ended: (() -> Void)?
    guard let work = workEffects.bind(VAULT_WORK_ADDRESS_SCAN, root: root, protect: protect,
      retire: { [weak self] _ in self?.interrupt() }, ended: { ended?() }) else {
      root.close(); completion(.failure(hasCleanupFault ? .storage : .busy)); return
    }
    let current = Flow(id: id, alias: alias, root: root, work: work)
    ended = { [weak current] in current?.ended?() }
    flow = current
    let status = report(VAULT_LIFECYCLE_SCAN_START, current)
    guard status == 0 else {
      flow = nil; root.close()
      completion(.failure(VaultNativeStatusTable.addressVerificationFailure(status))); return
    }
    let state = current.state
    completion(state.phase == VAULT_FLOW_SCANNING ? .success(Adoption(handle: alias)) : .failure(failure(state)))
  }

  /// Rust already moved the unified candidate into a check on the root's work.
  func adoptUnified(id: String, status: UInt32, storageOwner: IOSVaultStorageGate.Owner,
                    bindCapture: (String) -> Bool) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard status == 0 else {
      let failure = VaultNativeStatusTable.vaultBeginRejectionFailure(status)
      if failure == nil { storageOwner.privateWork?.fault(); storageOwner.block() }
      return .failure(hasCleanupFault ? .storage : failure ?? .storage)
    }
    guard let work = storageOwner.privateWork else { return .failure(.storage) }
    guard flow == nil, storageOwner.isCurrent, foreground(),
          let alias = IOSUnifiedScanCommand.identity(makeAlias()),
          bindCapture(alias) else {
      lifecycle.send(VAULT_LIFECYCLE_FLOW_END, work.ticket)
      return .failure(hasCleanupFault ? .storage : .cancelled)
    }
    flow = Flow(id: id, alias: alias, root: storageOwner, work: work)
    return .success(["version": 1, "id": id, "handle": alias])
  }

  func isPresentationReady(id: String, handle: String) -> Bool {
    guard let flow, flow.id == id, flow.alias == handle, flow.root.isCurrent, foreground() else { return false }
    return flow.state.phase == VAULT_FLOW_PRESENTING
  }
  func ownsHandle(_ handle: String) -> Bool { flow?.alias == handle }
  func workTicket(forHandle handle: String) -> UInt64? {
    guard let flow, flow.alias == handle else { return nil }
    return flow.work.ticket
  }
  func ownerRoot(forTicket ticket: UInt64) -> IOSVaultStorageGate.Owner? {
    guard let flow, flow.work.ticket == ticket else { return nil }
    return flow.root
  }
  func storageOwner(for handle: String) -> IOSVaultStorageGate.Owner? {
    guard let flow, flow.alias == handle, flow.root.isCurrent, flow.state.phase < VAULT_FLOW_CLOSING else { return nil }
    return flow.root
  }
  func allowsCamera(_ handle: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let flow, flow.alias == handle, foreground() else { return false }
    return flow.state.phase == VAULT_FLOW_SCANNING
  }
  /// Explicit Rust frame reply decides this call; native never infers
  /// acceptance from effect bits or from a later live phase read.
  func acceptCandidate(_ handle: String, text: String) -> CandidateReply {
    precondition(Thread.isMainThread)
    guard let flow, flow.alias == handle else { return .inactive }
    var bytes = Array(text.utf8)
    defer { bytes.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let result = bytes.withUnsafeBufferPointer { vault_flow_fragment(flow.work.ticket, $0.baseAddress, $0.count) }
    lifecycle.apply(result)
    guard result.status == 0 else { return .inactive }
    switch result.reply {
    case VAULT_CAMERA_FRAME_TERMINAL:
      return .accepted
    case VAULT_CAMERA_FRAME_PROGRESS, VAULT_CAMERA_FRAME_PAUSED:
      return .invalid
    default:
      return .inactive
    }
  }

  /// Relays the address flow fact after physical close reported camera event 64.
  @discardableResult
  func cameraCaptureClosed(ownerTicket: UInt64) -> Bool {
    precondition(Thread.isMainThread)
    guard let flow, flow.work.ticket == ownerTicket, flow.state.phase == VAULT_FLOW_STOPPING,
          report(VAULT_LIFECYCLE_CAMERA_CLOSED, flow) == 0 else { return false }
    return flow.state.phase == VAULT_FLOW_CANDIDATE
  }

  func verify(id: String, completion: @escaping Verified) {
    precondition(Thread.isMainThread)
    guard let flow, flow.id == id else { completion(.failure(.cancelled)); return }
    guard flow.verified == nil else { completion(.failure(.busy)); return }
    flow.verified = completion
    let status = report(VAULT_LIFECYCLE_ADDRESS_VERIFY, flow)
    if status != 0 { answer(flow, .failure(VaultNativeStatusTable.addressVerificationFailure(status))) }
  }
  @discardableResult func cancel(id: String, userCancelled: Bool = false) -> Bool {
    precondition(Thread.isMainThread)
    guard let flow, flow.id == id else { return false }
    report(userCancelled ? VAULT_LIFECYCLE_SCAN_CANCEL : VAULT_LIFECYCLE_FLOW_END, flow)
    return true
  }
  func cancelHandle(_ handle: String) { if ownsHandle(handle) { interrupt() } }
  func interrupt() { if let flow { cancel(id: flow.id) } }
  func acknowledgeHidden(id: String, completion: @escaping (Result<Bool, IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let flow, flow.id == id else { completion(hasCleanupFault ? .failure(.storage) : .success(false)); return }
    flow.hidden.append(completion)
    reportCameraHidden(flow.work.ticket)
    let status = report(VAULT_LIFECYCLE_HIDDEN, flow)
    if status != 0 { flow.hidden.popLast()?(.failure(VaultNativeStatusTable.addressVerificationFailure(status))) }
  }

  /// Runs one address effect of a lifecycle result. Explicit cases; unknown or
  /// retired bits never fall through to a flow change.
  func effect(_ effect: UInt32) {
    guard let flow else { return }
    switch effect {
    case VAULT_LIFECYCLE_EFFECT_ADDRESS_VERIFY: runVerify(flow)
    case VAULT_LIFECYCLE_EFFECT_FLOW_COVER: protect()
    case VAULT_LIFECYCLE_EFFECT_FLOW_RETIRE:
      flow.result?.close(); flow.result = nil
      revoke(flow.id)
      report(VAULT_LIFECYCLE_EFFECTS_DONE, flow)
    case VAULT_LIFECYCLE_EFFECT_FLOW_CHANGED: changed(flow)
    default: break
    }
  }

  @discardableResult private func report(_ event: UInt32, _ flow: Flow, fault: Bool = false) -> UInt32 {
    lifecycle.send(event, flow.work.ticket, facts: (foreground() ? VAULT_FACT_FOREGROUND : 0) |
      (fault ? VAULT_FACT_CLEANUP_FAULT : 0)).status
  }
  private func runVerify(_ flow: Flow) {
    // The use keeps the root, and so the ticket, until the worker returned.
    guard let use = try? flow.root.acquireUse() else { report(VAULT_LIFECYCLE_WORK_DONE, flow); return }
    worker.async {
      var value = vault_address_verify(flow.work.ticket)
      let result = IOSAddressVerificationResult.accept(&value)
      withUnsafeMutableBytes(of: &value) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      DispatchQueue.main.async {
        flow.result = try? result.get()
        var fault = false
        if case .failure(.storage) = result { fault = true }
        self.report(VAULT_LIFECYCLE_WORK_DONE, flow, fault: fault)
        if flow.state.phase != VAULT_FLOW_PRESENTING { flow.result?.close(); flow.result = nil }
        use.close()
      }
    }
  }
  private func failure(_ state: VaultFlowSnapshot) -> IOSVaultFailure {
    state.refusal == 0 ? .cancelled : VaultNativeStatusTable.addressVerificationFailure(state.refusal)
  }
  private func answer(_ flow: Flow, _ value: Result<[String: Any], IOSVaultFailure>) {
    let verified = flow.verified; flow.verified = nil
    verified?(value)
  }
  private func changed(_ flow: Flow) {
    let state = flow.state
    if state.phase == VAULT_FLOW_PRESENTING, let shown = flow.result?.presentation(handle: flow.alias) {
      answer(flow, .success(shown)); return
    }
    guard state.phase >= VAULT_FLOW_DRAINED else { return }
    if hasCleanupFault { flow.root.block() }
    answer(flow, .failure(failure(state)))
    guard state.phase == VAULT_FLOW_CLOSED else { return }
    self.flow = nil
    let reply = flow.root.retainTerminalReply()
    let finish = { [self] in
      defer { reply?.close() }
      flow.hidden.forEach { $0(hasCleanupFault ? .failure(.storage) : .success(true)) }
      flow.hidden.removeAll(); flow.ended = nil
    }
    // A standalone reply follows the end of its own work, after the last child.
    let standalone = flow.work.kind == VAULT_WORK_ADDRESS_SCAN
    if standalone { flow.ended = finish }
    flow.root.close()
    if !standalone { finish() }
  }
}
