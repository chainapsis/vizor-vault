import CoreFoundation
import Foundation

/// Owns one neutral native scan through exact transfer or verified cleanup.
/// Rust owns classification, the candidate bytes, the selection mailbox,
/// selection/alias decisions and retirement. Native keeps the OS capture,
/// camera alias, preview/effects and channel wire shapes, reports facts and
/// runs the effects it gets back.
final class IOSUnifiedScanCoordinator {
  enum IntakeResult: Equatable { case unsupported, candidate, inactive }
  struct SelectionSession {
    let selection: IOSUnifiedScanCommand.Selection
    let selectedHandle: String
    let session: [String: Any]
    let requestState: String?
    let progress: [String: UInt32]?
  }

  typealias AddressNative = (
    UInt64, @escaping (UInt32?) -> Void
  ) -> Void
  typealias RoundNative = (
    UInt64, @escaping (VaultRoundScanResult?) -> Void
  ) -> Void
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

  struct PendingFailure {
    let failure: IOSVaultFailure
    let needsFlowFailureReport: Bool
  }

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
    var lastGuidance: (code: UInt32, network: UInt32)?
    var candidatePublished = false
    var errorPublished = false
    var adoptStarted = false
    var adoptRunning = false
    var adoptCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var pendingFailure: PendingFailure?
    var userCancelled = false
    var cameraRegistrationFailed = false
    var unpublished = false
    var retireStarted = false
    var retireFlight = false
    var retireReported = false
    var retireFault = false
    var cleanup: Result<Void, IOSVaultFailure>?
    var cleanupWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
    var hidden = false
    var finalizeFailed = false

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
    var retired: Bool
    var lastHintedRevision: UInt32
    var unique: UInt32
    var expected: UInt32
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

    init(
      id: String,
      selection: IOSUnifiedScanCommand.Selection,
      record: IOSCaptureCleanupRecord
    ) {
      self.id = id
      self.selection = selection
      self.record = record
    }
  }

  let storageGate: IOSVaultStorageGate
  let lifecycle: IOSLifecycleDriver
  let foreground: () -> Bool
  let unifiedSnapshot: (UInt64) -> VaultFlowSnapshot
  let consume: (UInt64, UInt32) -> UInt32
  let unifiedReport: (UInt64, UInt32, UInt32, UInt32) -> VaultLifecycleResult
  let unifiedFragment: (UInt64, [UInt8]) -> VaultLifecycleResult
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
  var lastClosed: (id: String, handle: String, generation: Int64)?

  init(
    workEffects: IOSPrivateWorkEffects,
    retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void,
    storageGate: IOSVaultStorageGate,
    lifecycle: IOSLifecycleDriver,
    foreground: @escaping () -> Bool,
    snapshot: @escaping (UInt64) -> VaultFlowSnapshot,
    consume: @escaping (UInt64, UInt32) -> UInt32,
    report: @escaping (UInt64, UInt32, UInt32, UInt32) -> VaultLifecycleResult,
    fragment: @escaping (UInt64, [UInt8]) -> VaultLifecycleResult,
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
    selectedStateChanged: @escaping ([String: Any]) -> Void,
    event: @escaping ([String: Any]) -> Void,
    keepAwake: @escaping (String, Bool) -> Void = { _, _ in },
    makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias
  ) {
    self.storageGate = storageGate
    self.lifecycle = lifecycle
    self.foreground = foreground
    self.unifiedSnapshot = snapshot
    self.consume = consume
    self.unifiedReport = report
    self.unifiedFragment = fragment
    self.protect = protect
    self.adoptAddressNative = adoptAddressNative
    self.adoptRoundNative = adoptRoundNative
    self.prepareRoundHandle = prepareRoundHandle
    self.registerCamera = registerCamera
    self.clearCamera = clearCamera
    self.closeCamera = closeCamera
    self.transferCamera = transferCamera
    self.adoptAddress = adoptAddress
    self.captureRegistry = captureRegistry
    self.releaseCaptureRoot = releaseCaptureRoot
    self.adoptRound = adoptRound
    self.cancelSelected = cancelSelected
    self.event = event
    self.selectedStateChanged = selectedStateChanged
    self.keepAwake = keepAwake
    self.makeAlias = makeAlias
    self.workEffects = workEffects
    self.retireRoot = retireRoot
  }

  var hasOwner: Bool { operation != nil }
  var currentId: String? { operation?.id }
  var hasPrivatePresentation: Bool { operation != nil }
  var requiresPrivacyCover: Bool {
    precondition(Thread.isMainThread)
    if hasCleanupFault { return true }
    guard let current = operation else { return false }
    let state = unifiedSnapshot(current.ticket)
    return state.phase >= VAULT_UNIFIED_PHASE_CLOSING &&
      state.phase <= VAULT_UNIFIED_PHASE_CLOSED
  }

  func snapshot(_ ticket: UInt64) -> VaultFlowSnapshot { unifiedSnapshot(ticket) }

  func markCleanupFault() {
    precondition(Thread.isMainThread)
    hasCleanupFault = true
  }

  func markCleanupFault(_ current: Operation) {
    hasCleanupFault = true
    current.storageOwner.block()
  }

  // MARK: - Effects

  /// Runs one unified effect of a lifecycle result. The lifecycle driver calls
  /// this in bit order; Rust already decided the phase and event stream.
  func effect(_ effect: UInt32) {
    precondition(Thread.isMainThread)
    switch effect {
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_REGISTER:
      cameraRegisterEffect()
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_FENCE:
      // The camera path fences its source queue when the candidate response
      // stops intake; `cameraFenced` reports CAMERA_QUIET when drained.
      break
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_CAMERA_CLOSE:
      // The camera path prepares and closes the terminal address capture; the
      // `cameraStopped` path reports CAMERA_CLOSED once drained.
      break
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_COVER:
      protect()
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_RETIRE:
      retireEffect()
    case VAULT_LIFECYCLE_EFFECT_UNIFIED_CHANGED:
      changedEffect()
    default:
      break
    }
  }

  private func cameraRegisterEffect() {
    guard let current = operation else { return }
    if !registerCamera(current.alias) {
      current.cameraRegistrationFailed = true
      return
    }
    keepAwake(current.id, true)
  }

  @discardableResult
  func sendEvent(_ event: UInt32, _ current: Operation,
                 fault: Bool? = nil, extra: UInt32 = 0,
                 deliberate: Bool = false) -> VaultLifecycleResult {
    var facts: UInt32 = extra
    if foreground() { facts |= VAULT_FACT_FOREGROUND }
    if deliberate { facts |= VAULT_FACT_DELIBERATE }
    if fault ?? hasCleanupFault { facts |= VAULT_FACT_CLEANUP_FAULT }
    return lifecycle.send(event, current.ticket, facts: facts)
  }

  @discardableResult
  func applyReport(_ ticket: UInt64, _ report: UInt32,
                   _ value: UInt32, _ extra: UInt32) -> VaultLifecycleResult {
    let result = unifiedReport(ticket, report, value, extra)
    lifecycle.apply(result)
    return result
  }

  @discardableResult
  func applyFragment(_ ticket: UInt64, _ bytes: [UInt8]) -> VaultLifecycleResult {
    let result = unifiedFragment(ticket, bytes)
    lifecycle.apply(result)
    return result
  }

  @discardableResult
  func applyFlowFailure(_ current: Operation, _ failure: IOSVaultFailure) -> VaultLifecycleResult {
    let code = Self.flowCode(failure)
    let extra: UInt32 = code == VAULT_FLOW_CODE_STORAGE
      ? VaultStatusCode.internalError : 0
    return applyReport(current.ticket, VAULT_FLOW_REPORT_FLOW_FAILURE, code, extra)
  }

  @discardableResult
  func sendSelectedRetired(ticket: UInt64) -> VaultLifecycleResult {
    var facts: UInt32 = 0
    if foreground() { facts |= VAULT_FACT_FOREGROUND }
    if hasCleanupFault { facts |= VAULT_FACT_CLEANUP_FAULT }
    return lifecycle.send(VAULT_LIFECYCLE_UNIFIED_SELECTED_RETIRED, ticket, facts: facts)
  }

  @discardableResult
  func retireSelectedMailbox(_ id: String) -> Bool {
    guard var request = selectedRequest, request.id == id else { return false }
    if !request.retired {
      request.retired = true
      selectedRequest = request
      _ = sendSelectedRetired(ticket: request.ticket)
    } else {
      selectedRequest = request
    }
    return true
  }

  private func changedEffect() {
    guard let ticket = operation?.ticket ?? selectedRequest?.ticket else { return }
    let state = snapshot(ticket)
    if let current = operation, current.ticket == ticket {
      if state.phase == VAULT_UNIFIED_PHASE_SCANNING,
         state.guidance >= VAULT_FLOW_CODE_UNSUPPORTED_QR,
         state.guidance <= VAULT_FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK {
        if current.lastGuidance?.code != state.guidance ||
            current.lastGuidance?.network != state.detected_network {
          current.lastGuidance = (state.guidance, state.detected_network)
          self.event(envelope(current, phase: "unsupported", result: [
            "code": Self.flowCodeString(state.guidance),
            "detectedNetwork": Self.networkName(state.detected_network) ?? NSNull(),
          ]))
        }
      }
      if state.phase == VAULT_UNIFIED_PHASE_CANDIDATE, !current.candidatePublished {
        current.candidatePublished = true
        self.event(envelope(current, phase: "candidate", result: [:]))
      }
      if state.phase == VAULT_UNIFIED_PHASE_CLOSING,
         !current.errorPublished, let failure = Self.flowFailureResult(state) {
        current.errorPublished = true
        self.event(envelope(current, phase: "error", result: failure))
      }
      if state.phase == VAULT_UNIFIED_PHASE_CLOSED, current.hidden {
        finalizeClosed(current)
      }
    }
    if var request = selectedRequest, request.ticket == ticket,
       state.phase != VAULT_UNIFIED_PHASE_NONE,
       state.flags & VAULT_FLOW_FLAG_MAILBOX_RETIRED == 0,
       state.revision > 0 {
      request.unique = state.unique_fragments
      request.expected = state.expected_fragments
      if !request.retired, state.revision > request.lastHintedRevision {
        request.lastHintedRevision = state.revision
        selectedRequest = request
        self.selectedStateChanged([
          "version": 1, "id": request.id, "handle": request.handle,
          "revision": Int64(state.revision),
        ])
      } else {
        selectedRequest = request
      }
    }
  }

  private func retireEffect() {
    guard let current = operation else { return }
    if current.retireReported && !current.retireFlight {
      reportEffectsDone(current)
      return
    }
    guard !current.retireStarted else { return }
    current.retireStarted = true
    current.retireFlight = true
    keepAwake(current.id, false)
    let state = snapshot(current.ticket)
    let failure: IOSVaultFailure = state.refusal == 0
      ? .cancelled : VaultNativeStatusTable.unifiedFailure(state.refusal)
    closeCaptureForRetire(current, failure: failure) { [weak self] capture in
      guard let self else { return }
      self.onMain {
        guard self.operation === current else { return }
        var fault = self.hasCleanupFault
        if case .failure = capture {
          self.hasCleanupFault = true
          current.storageOwner.block()
          fault = true
        }
        let cancelOwner: (@escaping () -> Void) -> Void = { done in
          if let selection = current.selection, let selected = current.selectedHandle {
            self.cancelSelected(selection, current.id, selected,
              current.userCancelled && !fault) { result in
              if case .failure = result {
                self.hasCleanupFault = true
                current.storageOwner.block()
                fault = true
              }
              self.onMain(done)
            }
          } else {
            done()
          }
        }
        cancelOwner {
          guard self.operation === current else { return }
          if fault { current.storageOwner.block() }
          current.cleanup = self.hasCleanupFault ? .failure(.storage) : capture
          if current.unpublished && current.captureRecord == nil &&
              current.stop == nil && !self.hasCleanupFault {
            current.hidden = true
          }
          current.retireFlight = false
          current.retireReported = true
          current.retireFault = self.hasCleanupFault
          self.reportEffectsDone(current)
        }
      }
    }
  }

  private func reportEffectsDone(_ current: Operation) {
    guard operation === current else { return }
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_EFFECTS_DONE, current, fault: current.retireFault)
    if current.hidden, snapshot(current.ticket).phase == VAULT_UNIFIED_PHASE_DRAINED {
      _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, current)
    }
    maybeFinalizeClosed(current)
  }

  private func finalizeClosed(_ current: Operation) {
    guard operation === current else { return }
    if current.finalizeFailed {
      answerWaiters(current, .failure(.storage))
      return
    }
    if let record = current.captureRecord, let source = current.sourceConsumer,
       !record.hiddenAndRootReleased {
      guard record.acknowledgeHidden(consumer: source),
            releaseCaptureRoot(record),
            record.markRootReleased(capture: record.identity),
            captureRegistry.retire(record) else {
        hasCleanupFault = true
        current.storageOwner.block()
        current.finalizeFailed = true
        current.cleanup = .failure(.storage)
        answerWaiters(current, .failure(.storage))
        return
      }
      if let binding = selectedCaptureBinding, binding.record === record {
        binding.rootReleaseUse.close()
        selectedCaptureBinding = nil
        selectedCleanupFlight = nil
      }
      if let request = selectedRequest, request.id == current.id {
        _ = retireSelectedMailbox(current.id)
      }
    }
    if hasCleanupFault {
      current.storageOwner.block()
      current.finalizeFailed = true
      answerWaiters(current, .failure(.storage))
      return
    }
    let waiters = current.cleanupWaiters
    current.cleanupWaiters.removeAll()
    current.storageOwner.close()
    if operation === current { operation = nil }
    lastClosed = (current.id, current.alias, current.generation)
    waiters.forEach { $0(.success(())) }
  }

  private func maybeFinalizeClosed(_ current: Operation) {
    guard operation === current, current.hidden else { return }
    let state = snapshot(current.ticket)
    guard state.phase == VAULT_UNIFIED_PHASE_CLOSED else { return }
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

  func previewFailed(_ alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == alias else { return }
    let state = snapshot(current.ticket)
    guard state.phase != VAULT_UNIFIED_PHASE_NONE,
          state.phase < VAULT_UNIFIED_PHASE_CLOSING else { return }
    if current.adoptRunning {
      current.pendingFailure = PendingFailure(failure: .unavailable, needsFlowFailureReport: true)
    }
    if state.phase == VAULT_UNIFIED_PHASE_CANDIDATE ||
        state.phase == VAULT_UNIFIED_PHASE_STOPPING {
      _ = applyFlowFailure(current, .unavailable)
    } else {
      _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCEL, current)
      _ = applyFlowFailure(current, .unavailable)
    }
  }

  func cancelHandle(_ alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.alias == alias else { return }
    let state = snapshot(current.ticket)
    guard state.phase != VAULT_UNIFIED_PHASE_NONE,
          state.phase < VAULT_UNIFIED_PHASE_CLOSING else { return }
    if current.adoptRunning {
      current.pendingFailure = PendingFailure(failure: .cancelled, needsFlowFailureReport: false)
    }
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCEL, current)
  }

  func cancel(_ command: IOSUnifiedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    guard let current = matches(command) else {
      return closeReply(command, status: "absent")
    }
    let state = snapshot(current.ticket)
    if state.phase != VAULT_UNIFIED_PHASE_NONE,
       state.phase < VAULT_UNIFIED_PHASE_CLOSING {
      if current.adoptRunning {
        current.pendingFailure = PendingFailure(failure: .cancelled, needsFlowFailureReport: false)
      }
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
      if hasCleanupFault { completion(.failure(.storage)) }
      else { completion(.success(closeReply(command, status: "closed"))) }
      return
    }
    if current.finalizeFailed {
      completion(.failure(.storage))
      return
    }
    current.cleanupWaiters.append { cleanup in
      completion(cleanup.map { self.closeReply(command, status: "closed") })
    }
    current.hidden = true
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCELLED_HIDDEN, current)
    maybeFinalizeClosed(current)
  }

  /// Transient inactive keeps the exact owner.
  func didBecomeActive() {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, let current = operation,
          current.storageOwner.isCurrent else { return }
    let state = snapshot(current.ticket)
    guard state.phase == VAULT_UNIFIED_PHASE_SCANNING else { return }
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
    guard let current = operation else { return }
    let state = snapshot(current.ticket)
    guard state.phase != VAULT_UNIFIED_PHASE_NONE,
          state.phase < VAULT_UNIFIED_PHASE_CLOSING else { return }
    if current.adoptRunning {
      current.pendingFailure = PendingFailure(failure: .cancelled, needsFlowFailureReport: false)
    }
    _ = sendEvent(VAULT_LIFECYCLE_UNIFIED_CANCEL, current)
  }

  // MARK: - Selected mailbox observation

  func readSelected(_ command: IOSSelectedScanCommand) -> [String: Any] {
    precondition(Thread.isMainThread)
    func envelope(_ status: String) -> [String: Any] {
      ["version": 1, "id": command.id, "handle": command.handle, "status": status]
    }
    guard command.method == .read,
          let request = selectedRequest,
          request.id == command.id, request.handle == command.handle else {
      return envelope("absent")
    }
    var state = snapshot(request.ticket)
    if state.status != 0 {
      state = VaultFlowSnapshot(status: state.status, kind: 0, phase: VAULT_UNIFIED_PHASE_NONE,
        revision: 0, unique_fragments: 0, expected_fragments: 0, guidance: 0,
        detected_network: 0, refusal: 0, flags: 0)
    }
    if request.retired || state.flags & VAULT_FLOW_FLAG_MAILBOX_RETIRED != 0 {
      return envelope("retired")
    }
    if state.phase == VAULT_UNIFIED_PHASE_NONE || state.revision == 0 {
      return envelope("absent")
    }
    var reply = envelope("snapshot")
    reply["revision"] = Int64(state.revision)
    let phase: String
    if state.flags & VAULT_FLOW_FLAG_MAILBOX_REVOKED != 0 {
      phase = "revoked"
    } else if state.flags & VAULT_FLOW_FLAG_MAILBOX_ERROR != 0 {
      phase = "error"
    } else if state.flags & VAULT_FLOW_FLAG_MAILBOX_READY != 0 {
      phase = "scanReady"
    } else {
      phase = "scanning"
    }
    reply["phase"] = phase
    reply["consumed"] = state.flags & VAULT_FLOW_FLAG_CONSUMED != 0
    if phase == "error" || phase == "revoked" {
      if phase == "error", state.refusal != 0,
         VaultNativeStatusTable.unifiedRefusalStatuses.contains(state.refusal) {
        reply["nativeStatus"] = state.refusal
      } else {
        reply["code"] = Self.flowCodeString(state.guidance)
      }
    } else {
      reply["progress"] = [
        "uniqueFragments": state.unique_fragments,
        "expectedFragments": state.expected_fragments,
      ]
    }
    return reply
  }

  func consumeSelected(_ command: IOSSelectedScanCommand)
    -> Result<[String: Any]?, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard command.method == .consume, let expected = command.revision else {
      return .failure(.cancelled)
    }
    guard let request = selectedRequest,
          request.id == command.id, request.handle == command.handle else {
      return .success(nil)
    }
    guard expected > 0, expected <= Int64(UInt32.max) else {
      let reply: [String: Any] = [
        "version": 1, "id": request.id, "handle": request.handle,
        "status": "changed", "revision": expected,
      ]
      return .success(reply)
    }
    let outcome = consume(request.ticket, UInt32(expected))
    func reply(_ status: String) -> [String: Any] {
      ["version": 1, "id": request.id, "handle": request.handle,
       "status": status, "revision": expected]
    }
    switch outcome {
    case VAULT_FLOW_CONSUME_CONSUMED:
      return .success(reply("consumed"))
    case VAULT_FLOW_CONSUME_CHANGED:
      return .success(reply("changed"))
    case VAULT_FLOW_CONSUME_BUSY:
      return .failure(.busy)
    default:
      return .success(nil)
    }
  }

  func observeSelectedEvent(_ value: [String: Any]) {
    precondition(Thread.isMainThread)
    guard value["version"] as? Int == 1,
          value["kind"] as? String == "sharedSpend",
          let id = value["id"] as? String,
          let phase = value["phase"] as? String,
          let result = value["result"] as? [String: Any],
          let request = selectedRequest, request.id == id,
          !request.retired else { return }
    switch phase {
    case "scanProgress":
      guard Set(result.keys) == ["uniqueFragments", "expectedFragments"],
            let unique = Self.strictUInt32(result["uniqueFragments"]),
            let expected = Self.strictUInt32(result["expectedFragments"]) else {
        _ = applyReport(request.ticket, VAULT_FLOW_REPORT_FAILURE, VAULT_FLOW_CODE_NATIVE, 0)
        return
      }
      selectedRequest?.unique = unique
      selectedRequest?.expected = expected
      _ = applyReport(request.ticket, VAULT_FLOW_REPORT_PROGRESS, unique, expected)
    case "scanReady":
      guard result["handle"] as? String == request.handle else { return }
      let latest = selectedRequest ?? request
      _ = applyReport(request.ticket, VAULT_FLOW_REPORT_READY,
                      latest.unique, latest.expected)
    case "error":
      let mapped = Self.mailboxError(result)
      _ = applyReport(request.ticket, VAULT_FLOW_REPORT_FAILURE,
                      mapped.flowCode, mapped.nativeStatus)
    case "revoked":
      _ = applyReport(request.ticket, VAULT_FLOW_REPORT_REVOKED,
                      VAULT_FLOW_CODE_CANCELLED, 0)
    default:
      break
    }
  }

  // MARK: - Wire helpers

  func matches(_ command: IOSUnifiedScanCommand) -> Operation? {
    guard let current = operation, command.id == current.id,
          command.handle == current.alias, command.generation == current.generation else { return nil }
    return current
  }

  func envelope(
    _ current: Operation, phase: String, result: [String: Any]
  ) -> [String: Any] {
    [
      "version": 1, "id": current.id, "handle": current.alias,
      "generation": current.generation, "phase": phase, "result": result,
    ]
  }

  func closeReply(_ command: IOSUnifiedScanCommand, status: String) -> [String: Any] {
    [
      "version": 1, "id": command.id, "handle": command.handle!,
      "generation": command.generation!, "status": status,
    ]
  }

  static func released(_ status: UInt32) -> Bool {
    VaultNativeStatusTable.releasedStatuses.contains(status)
  }

  static func errorCode(_ failure: IOSVaultFailure) -> String {
    let code = failure.channelCode
    return code.hasPrefix("vault_") ? String(code.dropFirst(6)) : code
  }

  static func strictUInt32(_ value: Any?) -> UInt32? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number),
          number.int64Value >= 0, number.int64Value <= Int64(UInt32.max) else { return nil }
    return UInt32(number.int64Value)
  }

  static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }

  static func networkName(_ network: UInt32) -> String? {
    switch network {
    case 1: return "mainnet"
    case 2: return "testnet"
    case 3: return "regtest"
    default: return nil
    }
  }

  static func flowCodeString(_ code: UInt32) -> String {
    switch code {
    case VAULT_FLOW_CODE_UNSUPPORTED_QR: return "unsupported_qr"
    case VAULT_FLOW_CODE_PAYMENT_LINK: return "payment_link"
    case VAULT_FLOW_CODE_ADDRESS_MALFORMED: return "address_malformed"
    case VAULT_FLOW_CODE_ADDRESS_TOO_LONG: return "address_too_long"
    case VAULT_FLOW_CODE_ADDRESS_TOO_LONG_WRONG_NETWORK: return "address_too_long_wrong_network"
    case VAULT_FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK: return "address_too_long_unavailable_network"
    case VAULT_FLOW_CODE_INACTIVE: return "inactive"
    case VAULT_FLOW_CODE_BUSY: return "busy"
    case VAULT_FLOW_CODE_CANCELLED: return "cancelled"
    case VAULT_FLOW_CODE_EXPIRED: return "expired"
    case VAULT_FLOW_CODE_DENIED: return "denied"
    case VAULT_FLOW_CODE_UNAVAILABLE: return "unavailable"
    case VAULT_FLOW_CODE_CAMERA_PERMISSION: return "camera_permission"
    case VAULT_FLOW_CODE_STORAGE: return "storage"
    case VAULT_FLOW_CODE_NATIVE: return "native"
    case VAULT_FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED: return "scan_purpose_request_not_allowed"
    case VAULT_FLOW_CODE_CONTEXT_CHANGED: return "context_changed"
    default: return "native"
    }
  }

  static func flowCode(_ failure: IOSVaultFailure) -> UInt32 {
    switch failure {
    case .inactive: return VAULT_FLOW_CODE_INACTIVE
    case .busy: return VAULT_FLOW_CODE_BUSY
    case .cancelled: return VAULT_FLOW_CODE_CANCELLED
    case .expired: return VAULT_FLOW_CODE_EXPIRED
    case .denied: return VAULT_FLOW_CODE_DENIED
    case .unavailable: return VAULT_FLOW_CODE_UNAVAILABLE
    case .storage: return VAULT_FLOW_CODE_STORAGE
    default: return VAULT_FLOW_CODE_NATIVE
    }
  }

  static func flowFailureResult(_ state: VaultFlowSnapshot) -> [String: Any]? {
    if state.refusal != 0 {
      return VaultNativeStatusTable.unifiedFailure(state.refusal).signingErrorResult
    }
    if state.guidance != 0 {
      return ["code": flowCodeString(state.guidance)]
    }
    return nil
  }

  private static func mailboxError(_ result: [String: Any]) -> (flowCode: UInt32, nativeStatus: UInt32) {
    if Set(result.keys) == ["nativeStatus"] {
      if let status = strictUInt32(result["nativeStatus"]),
         VaultNativeStatusTable.unifiedFailure(status).nativeStatus != nil {
        return (VAULT_FLOW_CODE_NATIVE, status)
      }
      return (VAULT_FLOW_CODE_NATIVE, 0)
    }
    let code = result["code"] as? String ?? "native"
    if let flow = localFlowCode(code) { return (flow, 0) }
    if let status = unifiedRefusalStatus(for: code) {
      return (VAULT_FLOW_CODE_NATIVE, status)
    }
    return (VAULT_FLOW_CODE_NATIVE, 0)
  }

  private static func localFlowCode(_ code: String) -> UInt32? {
    switch code {
    case "inactive": return VAULT_FLOW_CODE_INACTIVE
    case "busy": return VAULT_FLOW_CODE_BUSY
    case "cancelled": return VAULT_FLOW_CODE_CANCELLED
    case "expired": return VAULT_FLOW_CODE_EXPIRED
    case "denied": return VAULT_FLOW_CODE_DENIED
    case "unavailable": return VAULT_FLOW_CODE_UNAVAILABLE
    case "camera_permission": return VAULT_FLOW_CODE_CAMERA_PERMISSION
    case "storage": return VAULT_FLOW_CODE_STORAGE
    case "native": return VAULT_FLOW_CODE_NATIVE
    default: return nil
    }
  }

  private static func unifiedRefusalStatus(for code: String) -> UInt32? {
    switch code {
    case "invalid_input": return 1
    case "binding_mismatch": return 3
    case "signing_failed": return 8
    case "network_mismatch": return 11
    case "resource_limit": return 13
    case "unsupported_address": return 19
    case "consensus_branch_expiry": return 20
    case "one_time_address_verification_disabled": return 21
    case "unsupported_request": return 22
    case "unsupported_version": return 23
    case "round_continuation_unavailable": return 26
    case "external_sapling_recipient": return 27
    case "orchard_inflow": return 28
    case "sapling_new_funds": return 29
    case "mixed_purpose": return 30
    case "expiry_out_of_range": return 31
    case "multiple_external_recipients": return 34
    case "retired_request": return 35
    default: return nil
    }
  }
}
