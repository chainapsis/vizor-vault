import CoreFoundation
import Foundation

/// Runs what Rust decides for one unified scan: OS capture records, camera
/// aliases, preview effects and channel wire shapes. Rust owns classification,
/// candidate bytes, the selection mailbox and retirement order.
final class IOSUnifiedScanCoordinator {
  enum IntakeResult: Equatable { case unsupported, candidate, inactive }

  typealias AddressNative = (UInt64, @escaping (UInt32?) -> Void) -> Void
  typealias RoundNative = (UInt64, @escaping (VaultRoundScanResult?) -> Void) -> Void
  typealias AdoptAddress = (
    String, UInt32, IOSVaultStorageGate.Owner, IOSUnifiedCaptureStop, (String) -> Bool
  ) -> Result<[String: Any], IOSVaultFailure>
  typealias AdoptRound = (
    String, VaultRoundScanResult,
    IOSVaultStorageGate.Owner, String, IOSUnifiedCaptureStop?
  ) -> Result<(session: [String: Any], requestState: String), IOSVaultFailure>
  typealias CancelSelected = (
    IOSUnifiedScanCommand.Selection, String, String, Bool,
    @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Void
  typealias CloseCamera = (
    IOSCameraAdmission, @escaping (IOSUnifiedCaptureStop?) -> Void
  ) -> Bool

  struct PendingFailure { let failure: IOSVaultFailure }

  final class Operation {
    let id: String
    let alias: String
    let generation: Int64
    let ticket: UInt64
    let work: IOSPrivateWorkRegistration
    let storageOwner: IOSVaultStorageGate.Owner
    var selection: IOSUnifiedScanCommand.Selection?
    var selectedHandle: String?
    var stop: IOSUnifiedCaptureStop?
    var sourceAdmission: IOSCameraAdmission?
    var captureRecord: IOSCaptureCleanupRecord?
    var sourceConsumer: IOSCaptureConsumer?
    var selectedConsumer: IOSCaptureConsumer?
    var terminalSourceConsumer: IOSCaptureConsumer?
    var adoptRunning = false
    var adoptCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var pendingFailure: PendingFailure?
    var userCancelled = false
    var cameraRegistrationFailed = false
    var unpublished = false
    var cleanup: Result<Void, IOSVaultFailure>?
    var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
    var hidden = false

    init(id: String, alias: String, generation: Int64, ticket: UInt64,
         work: IOSPrivateWorkRegistration, storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.alias = alias; self.generation = generation
      self.ticket = ticket; self.work = work; self.storageOwner = storageOwner
    }
  }

  struct SelectedRequestInfo {
    let ticket: UInt64
    let id: String
    let handle: String
    var lastHintedRevision: UInt32
  }

  struct SelectedCaptureBinding {
    let id: String
    let selection: IOSUnifiedScanCommand.Selection
    let consumer: IOSCaptureConsumer
    let record: IOSCaptureCleanupRecord
    let storageOwner: IOSVaultStorageGate.Owner
    /// Metadata-only release barrier. Camera work drains independently; the
    /// shared root remains reserved until the rendered-hidden acknowledgement
    /// releases the exact retained capture.
    let rootReleaseUse: IOSVaultStorageGate.Use
    var selectionAcknowledged: Bool
  }

  final class SelectedCleanupFlight {
    let id: String
    let selection: IOSUnifiedScanCommand.Selection
    let record: IOSCaptureCleanupRecord
    var hiddenConsumer: IOSCaptureConsumer?
    var result: Bool?
    var waiters: [(Bool) -> Void] = []

    init(id: String, selection: IOSUnifiedScanCommand.Selection,
         record: IOSCaptureCleanupRecord) {
      self.id = id; self.selection = selection; self.record = record
    }
  }

  let storageGate: IOSVaultStorageGate
  let lifecycle: IOSLifecycleDriver
  let foreground: () -> Bool
  var adoptAddressNative: AddressNative
  var adoptRoundNative: RoundNative
  let prepareRoundHandle: () -> String?
  let registerCamera: (String) -> Bool
  let clearCamera: (String) -> Void
  let closeCamera: CloseCamera
  let transferCamera: (IOSCameraAdmission, String) -> Bool
  let captureRegistry: IOSCaptureCleanupRegistry
  let releaseCaptureRoot: (IOSCaptureCleanupRecord) -> Bool
  let adoptAddress: AdoptAddress
  let adoptRound: AdoptRound
  let cancelSelected: CancelSelected
  let acknowledgeSelectedHidden: (IOSUnifiedScanCommand.Selection, String) -> Void
  let event: ([String: Any]) -> Void
  let selectedStateChanged: ([String: Any]) -> Void
  let keepAwake: (String, Bool) -> Void
  let workEffects: IOSPrivateWorkEffects
  let retireRoot: (IOSVaultStorageGate.Owner) -> Void
  let protect: () -> Void
  let makeAlias: () -> String?

  var operation: Operation?
  var selectedRequest: SelectedRequestInfo?
  var selectedCaptureBinding: SelectedCaptureBinding?
  var selectedCleanupFlight: SelectedCleanupFlight?
  var nextGeneration: Int64 = 0
  private(set) var hasCleanupFault = false

  init(
    workEffects: IOSPrivateWorkEffects,
    retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void,
    storageGate: IOSVaultStorageGate,
    lifecycle: IOSLifecycleDriver,
    foreground: @escaping () -> Bool,
    protect: @escaping () -> Void = {},
    adoptAddressNative: @escaping AddressNative,
    adoptRoundNative: @escaping RoundNative,
    prepareRoundHandle: @escaping () -> String? = { nil },
    registerCamera: @escaping (String) -> Bool,
    clearCamera: @escaping (String) -> Void,
    closeCamera: @escaping CloseCamera = { _, _ in false },
    transferCamera: @escaping (IOSCameraAdmission, String) -> Bool = { _, _ in false },
    captureRegistry: IOSCaptureCleanupRegistry = IOSCaptureCleanupRegistry(),
    releaseCaptureRoot: @escaping (IOSCaptureCleanupRecord) -> Bool = { _ in false },
    adoptAddress: @escaping AdoptAddress,
    adoptRound: @escaping AdoptRound,
    cancelSelected: @escaping CancelSelected,
    acknowledgeSelectedHidden: @escaping (IOSUnifiedScanCommand.Selection, String) -> Void = { _, _ in },
    selectedStateChanged: @escaping ([String: Any]) -> Void,
    event: @escaping ([String: Any]) -> Void,
    keepAwake: @escaping (String, Bool) -> Void = { _, _ in },
    makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias
  ) {
    self.storageGate = storageGate; self.lifecycle = lifecycle; self.foreground = foreground
    self.protect = protect
    self.adoptAddressNative = adoptAddressNative; self.adoptRoundNative = adoptRoundNative
    self.prepareRoundHandle = prepareRoundHandle
    self.registerCamera = registerCamera; self.clearCamera = clearCamera
    self.closeCamera = closeCamera; self.transferCamera = transferCamera
    self.adoptAddress = adoptAddress; self.captureRegistry = captureRegistry
    self.releaseCaptureRoot = releaseCaptureRoot; self.adoptRound = adoptRound
    self.cancelSelected = cancelSelected; self.acknowledgeSelectedHidden = acknowledgeSelectedHidden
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
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_REGISTER: cameraRegisterEffect()
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_COVER: protect()
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE: retireEffect()
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_CHANGED: changedEffect()
    default: break
    }
  }

  private func cameraRegisterEffect() {
    guard let current = operation else { return }
    if !registerCamera(current.alias) { current.cameraRegistrationFailed = true; return }
    keepAwake(current.id, true)
  }

  @discardableResult
  func sendEvent(_ event: UInt32, _ current: Operation,
                 fault: Bool? = nil, extra: UInt32 = 0,
                 deliberate: Bool = false) -> VaultLifecycleResult {
    var facts = extra
    if foreground() { facts |= VAULT_FACT_FOREGROUND }
    if deliberate { facts |= VAULT_FACT_DELIBERATE }
    if fault ?? hasCleanupFault { facts |= VAULT_FACT_CLEANUP_FAULT }
    return lifecycle.send(event, current.ticket, facts: facts)
  }

  @discardableResult
  func applyReport(_ ticket: UInt64, _ report: UInt32,
                   _ value: UInt32, _ extra: UInt32) -> VaultLifecycleResult {
    let result = vault_unified_report(ticket, report, value, extra)
    lifecycle.apply(result)
    return result
  }

  @discardableResult
  func applyFragment(_ ticket: UInt64, _ bytes: [UInt8]) -> VaultLifecycleResult {
    let result = bytes.withUnsafeBufferPointer {
      vault_flow_fragment(ticket, $0.baseAddress, $0.count)
    }
    lifecycle.apply(result)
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
    if var request = selectedRequest, request.ticket == ticket {
      let state = snapshot(ticket)
      if state.phase != VAULT_UNIFIED_PHASE_NONE,
         state.flags & VAULT_FLOW_FLAG_MAILBOX_RETIRED == 0,
         state.revision > 0, state.revision > request.lastHintedRevision {
        request.lastHintedRevision = state.revision
        selectedRequest = request
        selectedStateChanged([
          "version": 1, "id": request.id, "handle": request.handle,
          "revision": Int64(state.revision),
        ])
      }
    }
    if let current = operation, snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_CLOSED,
       current.hidden { finalizeClosed(current) }
  }

  private func retireEffect() {
    guard let current = operation else { return }
    if current.cleanup != nil { reportEffectsDone(current); return }
    keepAwake(current.id, false)
    let refusal = snapshot(current.ticket).refusal
    let failure: IOSVaultFailure = refusal == 0
      ? .cancelled : VaultNativeStatusTable.unifiedFailure(refusal)
    closeCaptureForRetire(current, failure: failure) { [weak self] capture in
      guard let self else { return }
      self.onMain {
        guard self.operation === current else { return }
        var fault = self.hasCleanupFault
        if case .failure = capture {
          self.hasCleanupFault = true; current.storageOwner.block(); fault = true
        }
        let cancelOwner: (@escaping () -> Void) -> Void = { done in
          guard let selection = current.selection, let selected = current.selectedHandle else {
            done(); return
          }
          self.cancelSelected(selection, current.id, selected, current.userCancelled && !fault) { result in
            if case .failure = result {
              self.hasCleanupFault = true; current.storageOwner.block(); fault = true
            }
            self.onMain(done)
          }
        }
        cancelOwner {
          guard self.operation === current else { return }
          if fault { current.storageOwner.block() }
          current.cleanup = self.hasCleanupFault ? .failure(.storage) : capture
          if current.unpublished && current.captureRecord == nil && current.stop == nil && !self.hasCleanupFault {
            current.hidden = true
          }
          self.reportEffectsDone(current)
        }
      }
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
    if let record = current.captureRecord, let source = current.sourceConsumer,
       !record.hiddenAndRootReleased {
      guard record.acknowledgeHidden(consumer: source), releaseCaptureRoot(record),
            record.markRootReleased(capture: record.identity), captureRegistry.retire(record) else {
        hasCleanupFault = true; current.storageOwner.block()
        answerWaiters(current, .failure(.storage)); return
      }
      if let binding = selectedCaptureBinding, binding.record === record {
        binding.rootReleaseUse.close(); selectedCaptureBinding = nil; selectedCleanupFlight = nil
      }
      if selectedRequest?.id == current.id { _ = retireSelectedMailbox(current.id) }
    }
    if hasCleanupFault {
      current.storageOwner.block(); answerWaiters(current, .failure(.storage)); return
    }
    let waiters = current.cleanupWaiters; current.cleanupWaiters.removeAll()
    current.storageOwner.close()
    if operation === current { operation = nil }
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
    if current.adoptRunning { current.pendingFailure = PendingFailure(failure: failure) }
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

  func observeSelectedEvent(_ value: [String: Any], progress: IOSSelectedScanProgress? = nil) {
    precondition(Thread.isMainThread)
    var payload = value
    if let progress, value["phase"] as? String == "scanReady" {
      var result = (payload["result"] as? [String: Any]) ?? [:]
      result["uniqueFragments"] = Int(progress.unique)
      result["expectedFragments"] = Int(progress.expected)
      payload["result"] = result
    }
    guard let id = value["id"] as? String, let request = selectedRequest,
          request.id == id, JSONSerialization.isValidJSONObject(payload),
          let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
    let handle = Array(request.handle.utf8)
    let result = data.withUnsafeBytes { raw in
      handle.withUnsafeBufferPointer { handleBytes in
        vault_flow_selected_event(
          request.ticket, raw.bindMemory(to: UInt8.self).baseAddress, data.count,
          handleBytes.baseAddress, handleBytes.count)
      }
    }
    lifecycle.apply(result)
    if result.status == VaultStatusCode.internalError,
       let record = selectedCaptureBinding?.record ?? operation?.captureRecord {
      record.failCleanup()
      _ = captureCleanupFailed(record)
    }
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

  static func flowCodeNamed(_ code: String) -> UInt32? {
    let bytes = Array(code.utf8)
    let named = bytes.withUnsafeBufferPointer { vault_flow_code_named($0.baseAddress, $0.count) }
    return named == UInt32.max ? nil : named
  }

  static func flowCode(_ failure: IOSVaultFailure) -> UInt32 {
    flowCodeNamed(errorCode(failure)) ?? VAULT_FLOW_CODE_NATIVE
  }

  static func refusalStatus(_ failure: IOSVaultFailure) -> UInt32 {
    let code = errorCode(failure)
    return VaultNativeStatusTable.rows.first {
      VaultNativeStatusTable.unifiedRefusalStatuses.contains($0.status) &&
        ($0.refusalCause == code || $0.channelCode == "vault_\(code)")
    }?.status ?? 0
  }
}
