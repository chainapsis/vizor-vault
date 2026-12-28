import CoreFoundation
import Foundation

/// Runs what Rust decides for one unified scan: Rust owns the flow phase,
/// camera slot, classification, candidate bytes, selection mailbox and
/// retirement order. Native relays camera events and flow facts only.
final class IOSUnifiedScanCoordinator {
  enum IntakeResult: Equatable { case unsupported, candidate, inactive, paused }

  typealias AddressNative = (UInt64, @escaping (UInt32?) -> Void) -> Void
  typealias RoundNative = (UInt64, @escaping (VaultRoundScanResult?) -> Void) -> Void
  typealias AdoptAddress = (
    String, UInt32, IOSVaultStorageGate.Owner, (String) -> Bool
  ) -> Result<[String: Any], IOSVaultFailure>
  typealias AdoptRound = (
    String, VaultRoundScanResult, IOSVaultStorageGate.Owner, String
  ) -> Result<(session: [String: Any], requestState: String), IOSVaultFailure>
  typealias CancelSelected = (
    IOSUnifiedScanCommand.Selection, String, String, Bool,
    @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Void

  final class Operation {
    let id: String
    let alias: String
    let generation: Int64
    let ticket: UInt64
    let storageOwner: IOSVaultStorageGate.Owner
    var selection: IOSUnifiedScanCommand.Selection?
    var selectedHandle: String?
    var adoptRunning = false
    var adoptCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var pendingFailure: IOSVaultFailure?
    var userCancelled = false
    var unpublished = false
    var cleanup: Result<Void, IOSVaultFailure>?
    var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
    var hidden = false

    init(id: String, alias: String, generation: Int64, ticket: UInt64,
         storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.alias = alias; self.generation = generation
      self.ticket = ticket; self.storageOwner = storageOwner
    }
  }

  struct SelectedRequestInfo {
    let ticket: UInt64
    let id: String
    let handle: String
  }

  struct SelectedPresentationInfo {
    let id: String
    let handle: String
    let selection: IOSUnifiedScanCommand.Selection
    let ticket: UInt64
  }

  let storageGate: IOSVaultStorageGate
  let lifecycle: IOSLifecycleDriver
  let foreground: () -> Bool
  var adoptAddressNative: AddressNative
  var adoptRoundNative: RoundNative
  let prepareRoundHandle: () -> String?
  let adoptAddress: AdoptAddress
  let adoptRound: AdoptRound
  let cancelSelected: CancelSelected
  let acknowledgeSelectedHidden: (IOSUnifiedScanCommand.Selection, String) -> Void
  let reportCameraHidden: (UInt64) -> Void
  let closeCameraForTerminalFrame: (UInt64, @escaping (Bool) -> Void) -> Void
  let verifyRoundAwaitingHidden: (String, Bool) -> Bool
  let openCameraIngress: (UInt64) -> Void
  let event: ([String: Any]) -> Void
  let selectedStateChanged: ([String: Any]) -> Void
  let keepAwake: (String, Bool) -> Void
  let workEffects: IOSPrivateWorkEffects
  let retireRoot: (IOSVaultStorageGate.Owner) -> Void
  let protect: () -> Void
  private let onClosed: () -> Void
  let makeAlias: () -> String?

  var operation: Operation?
  var selectedRequest: SelectedRequestInfo?
  var selectedPresentation: SelectedPresentationInfo?
  var retainedPresentationCleanup = false
  var nextGeneration: Int64 = 0
  private(set) var hasCleanupFault = false
  private var stopWaiters: [(ticket: UInt64, completion: (Bool) -> Void)] = []

  init(
    workEffects: IOSPrivateWorkEffects,
    retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void,
    storageGate: IOSVaultStorageGate,
    lifecycle: IOSLifecycleDriver,
    foreground: @escaping () -> Bool,
    protect: @escaping () -> Void = {},
    onClosed: @escaping () -> Void = {},
    adoptAddressNative: @escaping AddressNative,
    adoptRoundNative: @escaping RoundNative,
    prepareRoundHandle: @escaping () -> String? = { nil },
    adoptAddress: @escaping AdoptAddress,
    adoptRound: @escaping AdoptRound,
    cancelSelected: @escaping CancelSelected,
    acknowledgeSelectedHidden: @escaping (IOSUnifiedScanCommand.Selection, String) -> Void = { _, _ in },
    reportCameraHidden: @escaping (UInt64) -> Void = { _ in },
    closeCameraForTerminalFrame: @escaping (UInt64, @escaping (Bool) -> Void) -> Void = { _, done in done(false) },
    verifyRoundAwaitingHidden: @escaping (String, Bool) -> Bool = { _, _ in true },
    openCameraIngress: @escaping (UInt64) -> Void = { _ in },
    selectedStateChanged: @escaping ([String: Any]) -> Void,
    event: @escaping ([String: Any]) -> Void,
    keepAwake: @escaping (String, Bool) -> Void = { _, _ in },
    makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias
  ) {
    self.storageGate = storageGate; self.lifecycle = lifecycle; self.foreground = foreground
    self.protect = protect
    self.onClosed = onClosed
    self.adoptAddressNative = adoptAddressNative; self.adoptRoundNative = adoptRoundNative
    self.prepareRoundHandle = prepareRoundHandle
    self.adoptAddress = adoptAddress; self.adoptRound = adoptRound
    self.cancelSelected = cancelSelected; self.acknowledgeSelectedHidden = acknowledgeSelectedHidden
    self.reportCameraHidden = reportCameraHidden
    self.closeCameraForTerminalFrame = closeCameraForTerminalFrame
    self.verifyRoundAwaitingHidden = verifyRoundAwaitingHidden
    self.openCameraIngress = openCameraIngress
    self.event = event
    self.selectedStateChanged = selectedStateChanged; self.keepAwake = keepAwake
    self.makeAlias = makeAlias; self.workEffects = workEffects; self.retireRoot = retireRoot
  }

  var hasOwner: Bool { operation != nil }
  var currentId: String? { operation?.id }
  var hasPrivatePresentation: Bool { operation != nil }
  var requiresPrivacyCover: Bool {
    precondition(Thread.isMainThread)
    if hasCleanupFault { return true }
    guard let current = operation else { return false }
    let phase = snapshot(current.ticket).phase
    return phase >= VAULT_UNIFIED_PHASE_CLOSING && phase <= VAULT_UNIFIED_PHASE_CLOSED
  }

  func snapshot(_ ticket: UInt64) -> VaultFlowSnapshot { vault_unified_flow_snapshot(ticket) }
  func markCleanupFault() { precondition(Thread.isMainThread); hasCleanupFault = true }
  func markCleanupFault(_ current: Operation) {
    hasCleanupFault = true
    current.storageOwner.block()
  }

  // MARK: - Effects

  /// Runs one unified effect of a lifecycle result. Rust already decided the
  /// phase and event stream; effects run in bit order.
  func effect(_ effect: UInt32) {
    precondition(Thread.isMainThread)
    switch effect {
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_COVER: protect()
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE: retireEffect()
    case VAULT_SCAN_SIGNAL_UNIFIED_CHANGED: changedEffect()
    default: break
    }
  }

  @discardableResult
  func sendEvent(_ event: UInt32, _ current: Operation,
                 fault: Bool? = nil, extra: UInt32 = 0,
                 deliberate: Bool = false) -> VaultLifecycleResult {
    var facts = extra
    if foreground() { facts |= VAULT_FACT_FOREGROUND }
    if deliberate { facts |= VAULT_FACT_DELIBERATE }
    if fault ?? hasCleanupFault { facts |= VAULT_FACT_CLEANUP_FAULT }
    let result = lifecycle.send(event, current.ticket, facts: facts)
    notifyStopWaiters()
    return result
  }

  @discardableResult
  func applyReport(_ ticket: UInt64, _ report: UInt32,
                   _ value: UInt32, _ extra: UInt32) -> VaultLifecycleResult {
    let result = vault_unified_report(ticket, report, value, extra)
    lifecycle.apply(result)
    notifyStopWaiters()
    return result
  }

  @discardableResult
  func applyFragment(_ ticket: UInt64, _ bytes: [UInt8]) -> VaultLifecycleResult {
    let result = bytes.withUnsafeBufferPointer {
      vault_flow_fragment(ticket, $0.baseAddress, $0.count)
    }
    lifecycle.apply(result)
    notifyStopWaiters()
    return result
  }

  @discardableResult
  func applyFlowFailure(_ current: Operation, _ failure: IOSVaultFailure) -> VaultLifecycleResult {
    let code = Self.flowCode(failure)
    let status = Self.refusalStatus(failure)
    return applyReport(current.ticket, VAULT_FLOW_REPORT_FLOW_FAILURE, code,
      status != 0 ? status : code == VAULT_FLOW_CODE_STORAGE ? VaultStatusCode.internalError : 0)
  }

  @discardableResult
  func retireSelectedMailbox(_ id: String) -> Bool {
    guard let request = selectedRequest, request.id == id else { return false }
    var facts: UInt32 = foreground() ? VAULT_FACT_FOREGROUND : 0
    if hasCleanupFault { facts |= VAULT_FACT_CLEANUP_FAULT }
    _ = lifecycle.send(VAULT_LIFECYCLE_UNIFIED_SELECTED_RETIRED, request.ticket, facts: facts)
    return true
  }

  private func noticeObject(_ ticket: UInt64) -> [String: Any]? {
    let buffer = vault_flow_notice_ios(ticket)
    guard let pointer = buffer.data, buffer.len > 0 else { vault_mobile_free(buffer); return nil }
    let data = Data(bytes: pointer, count: buffer.len)
    vault_mobile_free(buffer)
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  private func changedEffect() {
    guard let ticket = operation?.ticket ?? selectedRequest?.ticket else { return }
    let notice = noticeObject(ticket)
    if let current = operation, let event = notice?["event"] as? [String: Any],
       let phase = event["phase"] as? String, let result = event["result"] as? [String: Any] {
      self.event(envelope(current, phase: phase, result: result))
    }
    if let request = selectedRequest, request.ticket == ticket,
       let hint = notice?["hint"] as? Int {
      selectedStateChanged([
        "version": 1, "id": request.id, "handle": request.handle, "revision": hint,
      ])
    }
    if let current = operation, snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_CLOSED,
       current.hidden { finalizeClosed(current) }
    notifyStopWaiters()
  }

  private func retireEffect() {
    guard let current = operation else { return }
    if current.cleanup != nil { reportEffectsDone(current); return }
    keepAwake(current.id, false)
    let cancelOwner: (@escaping () -> Void) -> Void = { [weak self] done in
      guard let self, let selection = current.selection, let selected = current.selectedHandle else {
        done(); return
      }
      self.cancelSelected(selection, current.id, selected, current.userCancelled && !self.hasCleanupFault) { result in
        if case .failure = result {
          self.hasCleanupFault = true; current.storageOwner.block()
        }
        self.onMain(done)
      }
    }
    cancelOwner { [weak self] in
      guard let self, self.operation === current else { return }
      if self.hasCleanupFault { current.storageOwner.block() }
      current.cleanup = self.hasCleanupFault ? .failure(.storage) : .success(())
      if current.unpublished && !self.hasCleanupFault { current.hidden = true }
      self.reportEffectsDone(current)
    }
  }

  private func reportEffectsDone(_ current: Operation) {
    guard operation === current else { return }
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_EFFECTS_DONE, current, fault: hasCleanupFault)
    if current.hidden, snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_DRAINED {
      _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, current)
    }
    maybeFinalizeClosed(current)
  }

  private func finalizeClosed(_ current: Operation) {
    guard operation === current, let cleanup = current.cleanup else { return }
    current.cleanup = nil
    if let selection = current.selection { acknowledgeSelectedHidden(selection, current.id) }
    if selectedRequest?.id == current.id { _ = retireSelectedMailbox(current.id) }
    if hasCleanupFault {
      current.storageOwner.block(); answerWaiters(current, .failure(.storage)); return
    }
    let waiters = current.cleanupWaiters; current.cleanupWaiters.removeAll()
    current.storageOwner.close()
    if operation === current {
      operation = nil
      onClosed()
    }
    waiters.forEach { $0(cleanup) }
  }

  private func maybeFinalizeClosed(_ current: Operation) {
    guard operation === current, current.hidden,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_CLOSED else { return }
    finalizeClosed(current)
  }

  private func answerWaiters(_ current: Operation, _ result: Result<Void, IOSVaultFailure>) {
    let waiters = current.cleanupWaiters
    current.cleanupWaiters.removeAll()
    waiters.forEach { $0(result) }
  }

  func onMain(_ body: @escaping () -> Void) {
    if Thread.isMainThread { body() } else { DispatchQueue.main.async(execute: body) }
  }

  // MARK: - Observation and cancellation

  private func openFlow(_ current: Operation) -> Bool {
    let phase = snapshot(current.ticket).phase
    return phase != VAULT_UNIFIED_PHASE_NONE && phase < VAULT_UNIFIED_PHASE_CLOSING
  }

  private func notePending(_ current: Operation, _ failure: IOSVaultFailure) {
    if current.adoptRunning { current.pendingFailure = failure }
  }

  func cancelHandle(_ alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == alias, openFlow(current) else { return }
    notePending(current, .cancelled)
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCEL, current)
  }

  func cancel(_ command: IOSUnifiedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    guard let current = matches(command) else { return closeReply(command, status: "absent") }
    if openFlow(current) {
      notePending(current, .cancelled)
      current.userCancelled = true
    }
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCEL, current, deliberate: true)
    return closeReply(command, status: "revoked")
  }

  func acknowledgeCancelledHidden(
    _ command: IOSUnifiedScanCommand,
    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    precondition(Thread.isMainThread)
    guard let current = matches(command) else {
      completion(hasCleanupFault ? .failure(.storage)
        : .success(closeReply(command, status: "closed")))
      return
    }
    let closedWithoutCleanup = snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_CLOSED &&
      current.cleanup == nil && current.hidden
    if closedWithoutCleanup {
      completion(hasCleanupFault ? .failure(.storage) : .success(closeReply(command, status: "closed")))
      return
    }
    current.cleanupWaiters.append { cleanup in
      completion(cleanup.map { self.closeReply(command, status: "closed") })
    }
    current.hidden = true
    reportCameraHidden(current.ticket)
    if sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, current).status != 0 {
      current.cleanupWaiters.removeLast(); current.hidden = false
      completion(.failure(.cancelled)); return
    }
    maybeFinalizeClosed(current)
  }

  /// Transient inactive keeps the exact owner.
  func didBecomeActive() {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, let current = operation,
          current.storageOwner.isCurrent,
          snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_SCANNING else { return }
    keepAwake(current.id, true)
  }

  /// A selected scanner may outlive its preview while retirement awaits hidden ACK.
  func restoreSelectedRequestKeepAwake(_ restore: () -> Void) {
    precondition(Thread.isMainThread)
    guard operation == nil || ownsSelected(.request) else { return }
    restore()
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation, openFlow(current) else { return }
    notePending(current, .cancelled)
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCEL, current)
  }

  // MARK: - Camera relay

  /// Relay the flow fact after the physical fence action reported CAMERA_FENCED.
  func cameraQuiet(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.ticket == ownerTicket else { return }
    let state = snapshot(current.ticket)
    guard state.phase == VAULT_UNIFIED_PHASE_STOPPING,
          state.kind == VAULT_UNIFIED_KIND_REQUEST else { return }
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CAMERA_QUIET, current)
  }

  /// Relay a Rust camera refusal (for example the 10 s start expiry) to the flow.
  func cameraFailed(ownerTicket: UInt64, failure: IOSVaultFailure) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.ticket == ownerTicket else { return }
    _ = applyFlowFailure(current, failure)
  }

  /// Relay the flow fact after physical close reported CAMERA_CAPTURE_CLOSED.
  func cameraClosed(ownerTicket: UInt64) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.ticket == ownerTicket else { return }
    let state = snapshot(current.ticket)
    guard state.phase == VAULT_UNIFIED_PHASE_STOPPING,
          state.kind == VAULT_UNIFIED_KIND_ADDRESS else { return }
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CAMERA_CLOSED, current)
  }

  func isTransferring(ownerTicket: UInt64) -> Bool {
    guard let current = operation, current.ticket == ownerTicket else { return false }
    return snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_TRANSFERRING
  }

  func selectedCameraHandle(forOwnerTicket ticket: UInt64) -> String? {
    guard let current = operation, current.ticket == ticket else { return nil }
    return current.selectedHandle
  }

  /// The frame coordinator stops its terminal response publication until the
  /// Rust-ordered fence or close reaches CANDIDATE (or a closing failure).
  func awaitCameraStop(ownerTicket: UInt64, completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    let phase = snapshot(ownerTicket).phase
    if phase == VAULT_UNIFIED_PHASE_CANDIDATE { completion(true); return }
    if phase == VAULT_UNIFIED_PHASE_NONE || phase >= VAULT_UNIFIED_PHASE_CLOSING {
      completion(false); return
    }
    stopWaiters.append((ownerTicket, completion))
  }

  private func notifyStopWaiters() {
    guard !stopWaiters.isEmpty else { return }
    let waiters = stopWaiters
    stopWaiters.removeAll()
    for waiter in waiters {
      let phase = snapshot(waiter.ticket).phase
      if phase == VAULT_UNIFIED_PHASE_CANDIDATE {
        waiter.completion(true)
      } else if phase == VAULT_UNIFIED_PHASE_NONE || phase >= VAULT_UNIFIED_PHASE_CLOSING {
        waiter.completion(false)
      } else {
        stopWaiters.append(waiter)
      }
    }
  }

  // MARK: - Selected mailbox observation

  private func jsonReply(_ ticket: UInt64, _ command: IOSSelectedScanCommand) -> [String: Any] {
    let id = Array(command.id.utf8), handle = Array(command.handle.utf8)
    let buffer = id.withUnsafeBufferPointer { idBytes in
      handle.withUnsafeBufferPointer { handleBytes in
        vault_flow_selected_read(ticket, idBytes.baseAddress, idBytes.count,
                                 handleBytes.baseAddress, handleBytes.count)
      }
    }
    let data = buffer.data.map { Data(bytes: $0, count: buffer.len) }
    vault_mobile_free(buffer)
    return data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
      ?? ["version": 1, "id": command.id, "handle": command.handle, "status": "absent"]
  }

  func readSelected(_ command: IOSSelectedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    guard command.method == .read, let request = selectedRequest,
          request.id == command.id, request.handle == command.handle else {
      return ["version": 1, "id": command.id, "handle": command.handle, "status": "absent"]
    }
    return jsonReply(request.ticket, command)
  }

  func consumeSelected(_ command: IOSSelectedScanCommand)
    -> Result<[String: Any]?, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard command.method == .consume, let expected = command.revision else { return .failure(.cancelled) }
    guard let request = selectedRequest,
          request.id == command.id, request.handle == command.handle else { return .success(nil) }
    func reply(_ status: String) -> [String: Any] {
      ["version": 1, "id": request.id, "handle": request.handle,
       "status": status, "revision": expected]
    }
    guard expected > 0, expected <= Int64(UInt32.max) else { return .success(reply("changed")) }
    switch vault_flow_consume(request.ticket, UInt32(expected)) {
    case VAULT_FLOW_CONSUME_CONSUMED: return .success(reply("consumed"))
    case VAULT_FLOW_CONSUME_CHANGED: return .success(reply("changed"))
    case VAULT_FLOW_CONSUME_BUSY: return .failure(.busy)
    default: return .success(nil)
    }
  }

  /// Returns whether Rust assigned this scanProgress/scanReady event to the
  /// live, unretired selected request mailbox. Native omits the direct
  /// sharedSpendEvent only then; every other event takes the direct path.
  @discardableResult
  func observeSelectedEvent(_ value: [String: Any],
                            progress: IOSSelectedScanProgress? = nil) -> Bool {
    precondition(Thread.isMainThread)
    guard let id = value["id"] as? String, let request = selectedRequest,
          request.id == id, JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value) else { return false }
    let handle = Array(request.handle.utf8)
    let packed = progress.map { (UInt64($0.unique) << 32) | UInt64($0.expected) } ?? UInt64.max
    let result = data.withUnsafeBytes { raw in
      handle.withUnsafeBufferPointer { handleBytes in
        vault_flow_selected_event(
          request.ticket, raw.bindMemory(to: UInt8.self).baseAddress, data.count,
          handleBytes.baseAddress, handleBytes.count, packed)
      }
    }
    lifecycle.apply(result)
    if result.status == VaultStatusCode.internalError {
      hasCleanupFault = true
      if let current = operation { current.storageOwner.block() }
    }
    return result.flags & VAULT_LIFECYCLE_FLAG_SELECTED_MAILBOX != 0
  }

  // MARK: - Wire helpers

  func matches(_ command: IOSUnifiedScanCommand) -> Operation? {
    guard let current = operation, command.id == current.id,
          command.handle == current.alias, command.generation == current.generation else {
      return nil
    }
    return current
  }

  func envelope(_ current: Operation, phase: String, result: [String: Any]) -> [String: Any] {
    ["version": 1, "id": current.id, "handle": current.alias,
     "generation": current.generation, "phase": phase, "result": result]
  }

  func closeReply(_ command: IOSUnifiedScanCommand, status: String) -> [String: Any] {
    ["version": 1, "id": command.id, "handle": command.handle!,
     "generation": command.generation!, "status": status]
  }

  static func errorCode(_ failure: IOSVaultFailure) -> String {
    let code = failure.channelCode
    return code.hasPrefix("vault_") ? String(code.dropFirst(6)) : code
  }

  static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }

  static func flowCode(_ failure: IOSVaultFailure) -> UInt32 {
    let bytes = Array(errorCode(failure).utf8)
    let named = bytes.withUnsafeBufferPointer { vault_flow_code_named($0.baseAddress, $0.count) }
    return named == UInt32.max ? VAULT_FLOW_CODE_NATIVE : named
  }

  static func refusalStatus(_ failure: IOSVaultFailure) -> UInt32 {
    let code = errorCode(failure)
    return VaultNativeStatusTable.rows.first {
      VaultNativeStatusTable.unifiedRefusalStatuses.contains($0.status) &&
        ($0.refusalCause == code || $0.channelCode == "vault_\(code)")
    }?.status ?? 0
  }
}
