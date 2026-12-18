import Foundation

/// Product owner for the canonical multi-round signing API. A logical id is
/// stable across stages; every camera, review, and display id is an app-only
/// alias. Rust tokens stay private to this object and the vault coordinator.
final class IOSSigningRoundCoordinator {
  struct Adoption {
    let handle: String
    let replacementCandidate: Bool
    init(handle: String, replacementCandidate: Bool = false) {
      self.handle = handle
      self.replacementCandidate = replacementCandidate
    }
  }
  struct UnifiedAdoption {
    let session: [String: Any]
    let requestState: String
  }
  typealias Acknowledge = (VaultNativeToken, @escaping (VaultRoundHiddenAcknowledgeResult) -> Void) -> Void
  /// Cleanup calls report only a settled native result and have no expiry.
  typealias DrainIntake = (VaultNativeToken, @escaping (UInt32) -> Void) -> Void
  typealias Review = (VaultNativeToken, TimeInterval, IOSVaultStorageGate.Owner,
                      @escaping (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void) -> Void
  typealias Finish = (VaultNativeToken, [UInt8], IOSVaultStorageGate.Owner,
                      IOSPhraseDiagnosticTrace, @escaping () -> Void,
                      @escaping (IOSSigningRoundFinishOutcome) -> Void) -> Void
  typealias Redisplay = (VaultRoundResponseHandle, TimeInterval, IOSVaultStorageGate.Owner,
                         IOSPhraseDiagnosticTrace,
                         @escaping (Result<IOSSigningRoundMetadata, IOSVaultFailure>) -> Void) -> Void
  typealias Frame = (VaultRoundResponseHandle, Int, IOSSigningRoundMetadata.Identity,
                    IOSVaultStorageGate.Owner, IOSSigningRoundFrameFence, IOSPhraseDiagnosticTrace,
                    @escaping (Result<IOSSharedSpendFrame, IOSVaultFailure>) -> Void) -> Void
  typealias Event = ([String: Any]) -> Void

  struct PreparedHandoff {
    let prepare: (VaultNativeToken, @escaping (VaultRoundPreparedResult) -> Void) -> Void
    let review: (VaultRoundPreparedResult, TimeInterval, IOSVaultStorageGate.Owner,
                 @escaping (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void) -> Void
    // nil means the lifecycle fence prevented dispatch. A native receipt,
    // including an ambiguous one, is never grounds for resubmitting a commit.
    let commit: (VaultNativeToken, [UInt8], TimeInterval, IOSVaultStorageGate.Owner,
                 @escaping (VaultRoundCommitResult?) -> Void) -> Void
    // Not cleanup: at its deadline the query reports the receipt still pending.
    let state: (VaultNativeToken, TimeInterval, @escaping (VaultRoundCommitResult) -> Void) -> Void
    let abort: (VaultNativeToken, @escaping (VaultRoundAbortResult) -> Void) -> Void
    let retire: (VaultNativeToken, VaultNativeToken?, @escaping (UInt32) -> Void) -> Void
  }

  enum Phase: Equatable {
    case scanning, awaitingCameraStop, awaitingHidden, preparing, committing, reviewing, authorizing, cancelling
  }
  final class Stage {
    let alias: String
    let scan: IOSNativeHandle<VaultNativeToken>
    var hidden: IOSNativeHandle<VaultNativeToken>?
    var phase: Phase = .scanning
    var finalProgress: IOSSelectedScanMailbox.Progress?
    var review: IOSSigningRoundReview?
    var reviewToken: IOSNativeHandle<VaultNativeToken>?
    var reviewId: String?
    var requestRetire: IOSNativeHandle<VaultNativeToken>?
    var diagnostics: IOSPhraseDiagnosticTrace?
    var preparationCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var resumePreparation: (() -> Void)?
    var prepared: IOSNativeHandle<VaultRoundPreparedResult>?
    var committed = false
    var originalId: String?
    var replacementId: String?
    var cancelCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var actionDeadline: TimeInterval?
    var nativeCallbacks = 0
    var cleanupReady: (() -> Void)?
    var cleanupFailed = false
    /// Vault work started by this stage has not reported back yet.
    var protectedRunning = false
    var lateAbortRetained: Bool?
    let replacementCandidate: Bool
    init(alias: String, scan: VaultNativeToken,
         replacementCandidate: Bool) {
      self.alias = alias; self.scan = IOSNativeHandle(scan)
      self.replacementCandidate = replacementCandidate
    }
    func closeHandles() {
      scan.close(); hidden?.close(); reviewToken?.close(); requestRetire?.close(); prepared?.close()
    }
    deinit { closeHandles() }
  }
  final class Response {
    let handle: IOSNativeHandle<VaultRoundResponseHandle>
    var metadata: IOSSigningRoundMetadata?
    let metadataIdentity: IOSSigningRoundMetadata.Identity
    var frameFence = IOSSigningRoundFrameFence()
    var framePending = false
    var displayId: String?
    let diagnostics: IOSPhraseDiagnosticTrace
    init(handle: IOSNativeHandle<VaultRoundResponseHandle>, metadata: IOSSigningRoundMetadata, displayId: String?,
         diagnostics: IOSPhraseDiagnosticTrace) {
      self.handle = handle; self.metadata = metadata; self.displayId = displayId
      self.metadataIdentity = metadata.identity
      self.diagnostics = diagnostics
    }
  }
  final class Operation {
    var id: String
    var nativeOperationId: String?
    let storageOwner: IOSVaultStorageGate.Owner
    var stage: Stage? {
      didSet { if oldValue !== stage { oldValue?.closeHandles() } }
    }
    var response: Response? {
      didSet { if oldValue !== response { oldValue?.handle.close() } }
    }
    var terminalCancel: IOSNativeHandle<VaultNativeToken>?
    var lifecycleTerminating = false
    /// The terminal close is waiting for native or protected work.
    var releasing = false
    var privacyRevocationSent = false
    var retained: Bool {
      storageOwner.privateWork?.retained(
        closing: lifecycleTerminating || privacyRevocationSent || pendingTermination != nil,
        rootLost: !storageOwner.isCurrent) == true
    }
    var pendingTermination: (requestedId: String, completion: (Result<[String: Any], IOSVaultFailure>) -> Void)?
    var abortedScan: (id: String, alias: String, response: Response)?
    init(id: String, storageOwner: IOSVaultStorageGate.Owner) {
      self.id = id; self.storageOwner = storageOwner
    }
  }

  private let now: () -> TimeInterval
  private let foreground: () -> Bool
  private let acknowledge: Acknowledge
  private let preparedHandoff: PreparedHandoff?
  private let review: Review
  private let finishProtected: Finish
  private let redisplayProtected: Redisplay
  private let fetchFrame: Frame
  private let cancelIntake: (VaultNativeToken) -> UInt32
  private let drainIntake: DrainIntake
  private let concealRequest: (VaultNativeToken) -> UInt32
  private let terminalCancel: (VaultNativeToken) -> UInt32
  private let cancelProtected: (@escaping (Bool) -> Void) -> Void
  private let clearCamera: (String) -> Void
  private let makeAlias: () -> String?
  private let concealDisplay: (String) -> Void
  private let endKeepAwake: (String) -> Void
  private let event: Event
  private let workEffects: IOSPrivateWorkEffects
  private let retireRoot: (IOSVaultStorageGate.Owner) -> Void
  private var operation: Operation?
  private(set) var hasCleanupFault = false {
    didSet { if hasCleanupFault { cleanupWatch.settle() } }
  }
  private let cleanupWatch: IOSSigningCleanupWatch

  init(workEffects: IOSPrivateWorkEffects, retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, acknowledge: @escaping Acknowledge,
       review: @escaping Review, finish: @escaping Finish, redisplay: @escaping Redisplay,
       frame: @escaping Frame,
       cancelIntake: @escaping (VaultNativeToken) -> UInt32,
       drainIntake: DrainIntake? = nil,
       concealRequest: @escaping (VaultNativeToken) -> UInt32,
       terminalCancel: @escaping (VaultNativeToken) -> UInt32,
       cancelProtected: @escaping (@escaping (Bool) -> Void) -> Void = { $0(true) },
       clearCamera: @escaping (String) -> Void,
       makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias,
       concealDisplay: @escaping (String) -> Void = { _ in },
       endKeepAwake: @escaping (String) -> Void = { _ in },
       event: @escaping Event, preparedHandoff: PreparedHandoff? = nil,
       schedule: @escaping IOSSigningCleanupWatch.Schedule = IOSSigningCleanupWatch.mainQueue) {
    cleanupWatch = IOSSigningCleanupWatch(schedule: schedule)
    self.now = now; self.foreground = foreground; self.acknowledge = acknowledge
    self.review = review; finishProtected = finish; redisplayProtected = redisplay; fetchFrame = frame
    self.cancelIntake = cancelIntake; self.concealRequest = concealRequest
    self.drainIntake = drainIntake ?? { token, completion in completion(cancelIntake(token)) }
    self.terminalCancel = terminalCancel; self.cancelProtected = cancelProtected; self.clearCamera = clearCamera
    self.makeAlias = makeAlias; self.concealDisplay = concealDisplay
    self.endKeepAwake = endKeepAwake; self.event = event
    self.workEffects = workEffects; self.retireRoot = retireRoot
    self.preparedHandoff = preparedHandoff
  }

  // A transient view for the handoff extension. Only that file can construct
  // HandoffAccess. No callbacks or operation handles are stored a second time.
  struct HandoffContext {
    fileprivate let owner: IOSSigningRoundCoordinator
    var operation: Operation? {
      get { owner.operation }
      nonmutating set { owner.operation = newValue }
    }
    func finishPreparedCallback(_ stage: Stage) { owner.finishPreparedCallback(stage) }
    @discardableResult
    func rollbackStage(
      _ current: Operation, stage: Stage, failure: IOSVaultFailure,
      drainAsynchronously: Bool = false
    ) -> Bool {
      owner.rollbackStage(current, stage: stage, failure: failure, drainAsynchronously: drainAsynchronously)
    }
    func terminateNow(
      _ current: Operation, completion: ((Result<[String: Any], IOSVaultFailure>) -> Void)? = nil
    ) { owner.terminateNow(current, completion: completion) }
    func markCleanupFault() { owner.hasCleanupFault = true }
    func settleCleanupWatchIfIdle() { owner.settleCleanupWatchIfIdle() }
    func terminateCurrent(_ failure: IOSVaultFailure) { owner.terminateCurrent(failure) }
    var now: () -> TimeInterval { owner.now }
    var foreground: () -> Bool { owner.foreground }
    var acknowledge: Acknowledge { owner.acknowledge }
    var preparedHandoff: PreparedHandoff? { owner.preparedHandoff }
    var review: Review { owner.review }
    var finishProtected: Finish { owner.finishProtected }
    var redisplayProtected: Redisplay { owner.redisplayProtected }
    var fetchFrame: Frame { owner.fetchFrame }
    var cancelIntake: (VaultNativeToken) -> UInt32 { owner.cancelIntake }
    var makeAlias: () -> String? { owner.makeAlias }
    var concealDisplay: (String) -> Void { owner.concealDisplay }
    var endKeepAwake: (String) -> Void { owner.endKeepAwake }
    var event: Event { owner.event }
    var workEffects: IOSPrivateWorkEffects { owner.workEffects }
    var retireRoot: (IOSVaultStorageGate.Owner) -> Void { owner.retireRoot }
  }

  func handoffContext(_: HandoffAccess) -> HandoffContext { HandoffContext(owner: self) }

  var hasOwner: Bool { operation != nil }
  func ownsResponse(id: String, displayId: String) -> Bool {
    operation?.id == id && operation?.response?.displayId == displayId
  }
  func activateKeepAwake(id: String, begin: (String) -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    guard current.stage?.phase == .scanning, foreground() else { return true }
    return begin(id)
  }

  func restoreKeepAwake(begin: (String) -> Bool) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, foreground(), let current = operation, let stage = current.stage else { return }
    if let resume = stage.resumePreparation {
      stage.resumePreparation = nil
      resume()
    } else if allowsCamera(stage.alias) {
      _ = begin(current.id)
    }
  }
  var hasPrivatePresentation: Bool {
    guard let current = operation else { return false }
    return current.stage != nil || current.response?.metadata != nil || current.response?.framePending == true
  }
  var requiresPrivacyCover: Bool { hasCleanupFault }
  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  func e2eRetainsResponse(nativeOperationId: String) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.nativeOperationId == nativeOperationId,
          current.stage == nil, let response = current.response else { return false }
    return response.metadata == nil && response.displayId == nil
  }
  #endif
  func canStart(id: String) -> Bool {
    guard let current = operation else { return true }
    guard !current.releasing, current.storageOwner.privateWork?.live == true else { return false }
    return current.response?.framePending != true && current.id == id && current.stage == nil &&
      current.response != nil
  }
  func reusableStorageOwner(id: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.id == id, current.stage == nil,
          current.response != nil, !current.releasing,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }

  // MARK: - Delayed cleanup notice

  private func cleanupPending(_ current: Operation) -> Bool {
    operation === current && !hasCleanupFault &&
      (current.lifecycleTerminating || current.pendingTermination != nil || current.stage?.phase == .cancelling)
  }

  /// Starts the one notice deadline of a cleanup that is now waiting.
  private func watchCleanup(_ current: Operation) {
    guard cleanupPending(current) else { return }
    cleanupWatch.arm { [weak self, weak current] in
      guard let self, let current else { return }
      self.reportDelayedCleanup(current)
    }
  }

  /// A caller that joins after the deadline is told again, so a late waiter
  /// sees the delayed state too.
  private func joinCleanup(_ current: Operation) {
    if cleanupWatch.overdue { reportDelayedCleanup(current) } else { watchCleanup(current) }
  }

  private func reportDelayedCleanup(_ current: Operation) {
    guard cleanupPending(current) else { return }
    event(envelope(current, phase: "cleanupDelayed", result: [:]))
  }

  /// A retained owner gets a fresh deadline for its next cleanup.
  private func settleCleanupWatchIfIdle() {
    if let current = operation, cleanupPending(current) { return }
    cleanupWatch.settle()
  }

  private func finishPreparedCallback(_ stage: Stage) {
    precondition(Thread.isMainThread && stage.nativeCallbacks > 0)
    stage.nativeCallbacks -= 1
    if stage.nativeCallbacks == 0 {
      let ready = stage.cleanupReady
      stage.cleanupReady = nil
      ready?()
      if let current = operation { rollbackPreparedOnExitIfReady(current, stage: stage) }
    }
  }

  private func rollbackPreparedOnExitIfReady(_ current: Operation, stage: Stage) {
    guard operation === current, current.stage === stage,
          stage.phase == .committing || stage.resumePreparation != nil,
          stage.prepared != nil, stage.nativeCallbacks == 0,
          current.lifecycleTerminating || current.pendingTermination != nil else { return }
    rollbackStage(current, stage: stage, failure: .cancelled)
  }

  func diagnostic(id: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return nil }
    return current.stage?.diagnostics?.wire ?? current.response?.diagnostics.wire
  }

  func cancelHandle(id: String, handle alias: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, let stage = current.stage,
          (stage.originalId ?? current.id) == id, stage.alias == alias,
          [.scanning, .awaitingCameraStop, .awaitingHidden, .preparing].contains(stage.phase) else { return }
    _ = rollbackStage(current, stage: stage, failure: .cancelled,
      drainAsynchronously: stage.phase == .preparing)
  }

  private func retainedAbortAssociation(_ current: Operation, id: String, alias: String) -> Bool {
    guard operation === current, current.id == id, let aborted = current.abortedScan,
          aborted.id == id, aborted.alias == alias else { return false }
    guard current.stage == nil, !current.lifecycleTerminating, current.pendingTermination == nil,
          !hasCleanupFault, current.storageOwner.isCurrent,
          current.response === aborted.response else {
      current.abortedScan = nil
      return false
    }
    return true
  }

  /// Called on the main thread after the exact camera/presentation drain.
  /// A saved native success may only lose retention, never acquire it later.
  func reconcileScanCancellation(id: String, handle alias: String, value: [String: Any])
    -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { return .failure(.storage) }
    let retained = value["retained"] as? Bool == true && operation.map {
      retainedAbortAssociation($0, id: id, alias: alias)
    } == true
    var reply = value
    reply["retained"] = retained
    return .success(reply)
  }

  func cancelScan(id: String, handle alias: String,
                  completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault else { completion(.failure(.storage)); return }
    guard let current = operation else {
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": false])); return
    }
    guard let stage = current.stage, stage.alias == alias,
          (stage.originalId ?? current.id) == id else {
      let retained = retainedAbortAssociation(current, id: id, alias: alias)
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": retained])); return
    }
    guard !stage.cleanupFailed else { completion(.failure(.storage)); return }
    if current.releasing {
      terminateNow(current) { closed in
        completion(closed.map { _ in ["version": 1, "id": id, "status": "revoked", "retained": false] })
      }
      joinCleanup(current)
      return
    }
    if stage.phase == .cancelling {
      // Earlier cancellation or autonomous camera/refusal cleanup already owns
      // the worker. Join its exact pending receipt rather than reporting
      // absence before it settles.
      let earlier = stage.cancelCompletion
      stage.cancelCompletion = { earlier?($0); completion($0) }
      joinCleanup(current)
      return
    }
    if stage.prepared == nil && ![.scanning, .awaitingCameraStop, .awaitingHidden, .preparing].contains(stage.phase) {
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": false])); return
    }
    stage.cancelCompletion = completion
    _ = rollbackStage(current, stage: stage, failure: .cancelled, drainAsynchronously: true)
    joinCleanup(current)
  }

  func cancelReview(id: String, reviewId: String,
                    completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    func cancelled(_ closed: Result<[String: Any], IOSVaultFailure>) {
      completion(closed.map { _ in ["version": 1, "id": id, "status": "cancelled", "retained": false] })
    }
    if let current = operation, current.id == id, current.stage?.reviewId == reviewId, current.lifecycleTerminating {
      // This review is already closing. Its settled result is the only answer.
      awaitTermination(current, cancelled)
      joinCleanup(current)
      return
    }
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.phase == .reviewing || stage.phase == .authorizing, stage.reviewId == reviewId,
          let token = stage.requestRetire else {
      let retained = operation.map { $0.id == id && $0.storageOwner.isCurrent && $0.response != nil } ?? false
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": retained])); return
    }
    let status = concealRequest(token.value)
    if !hasCleanupFault, stage.protectedRunning || status == VaultStatusCode.pending && current.terminalCancel != nil {
      // A published review has no predecessor to keep. Its exact terminal token
      // settles the request retirement that Rust has already started.
      endKeepAwake(current.id)
      awaitTermination(current, cancelled)
      beginRelease(current, status: status)
      return
    }
    guard VaultNativeStatusTable.releasedStatuses.contains(status) else {
      hasCleanupFault = true; current.storageOwner.block(); completion(.failure(.storage)); return
    }
    stage.review?.close(); current.stage = nil
    closeIfEmpty(current)
    cancelled(.success([:]))
  }

  func terminate(id: String,
                 completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      completion(.success(["version": 1, "id": id, "status": "absent"])); return
    }
    current.abortedScan = nil
    guard current.stage?.cleanupFailed != true else { completion(.failure(.storage)); return }
    if current.releasing {
      // The stage keeps the phase it had when its release began. Join that
      // release instead of starting another cleanup for the phase.
      awaitTermination(current, completion)
      joinCleanup(current)
      return
    }
    if current.response?.framePending == true {
      awaitTermination(current, completion)
      interrupt()
      joinCleanup(current)
      return
    }
    if let stage = current.stage, stage.phase == .scanning {
      awaitTermination(current, completion)
      precondition(stage.preparationCompletion == nil)
      stage.preparationCompletion = { result in
        guard case .failure(.storage) = result,
              let pending = current.pendingTermination else { return }
        current.pendingTermination = nil
        pending.completion(.failure(.storage))
      }
      _ = rollbackStage(
        current, stage: stage, failure: .cancelled, drainAsynchronously: true
      )
      return
    }
    if let phase = current.stage?.phase,
       phase == .preparing || phase == .committing || phase == .cancelling {
      awaitTermination(current, completion)
      if let stage = current.stage { rollbackPreparedOnExitIfReady(current, stage: stage) }
      joinCleanup(current)
      return
    }
    terminateNow(current, completion: completion)
    joinCleanup(current)
  }

  /// Every caller that joins a waiting close receives its one settled result.
  private func awaitTermination(
    _ current: Operation, _ completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void
  ) {
    let earlier = current.pendingTermination?.completion
    current.pendingTermination = (current.id, { earlier?($0); completion($0) })
  }

  /// Closes the owner. Every close that waits receives the one settled result.
  /// Rust may answer Pending while a worker still holds the round; that is not
  /// a failure, so the hidden owner stays installed until the drain settles.
  private func terminateNow(
    _ current: Operation, completion: ((Result<[String: Any], IOSVaultFailure>) -> Void)? = nil
  ) {
    if let completion { awaitTermination(current, completion) }
    guard !current.releasing else { return }
    if operation === current { endKeepAwake(current.id) }
    let status = releaseOwner(current)
    if !hasCleanupFault, status == VaultStatusCode.pending || current.stage?.protectedRunning == true {
      beginRelease(current, status: status)
    } else { finishRelease(current, status: status) }
  }

  private func releaseOwner(_ current: Operation) -> UInt32 {
    if let token = current.terminalCancel { return terminalCancel(token.value) }
    if let scan = current.stage?.scan { return cancelIntake(scan.value) }
    return VaultStatusCode.internalError
  }

  /// Hides the round, then waits for the native close and for protected work
  /// that is still running, in that order, before settling.
  private func beginRelease(_ current: Operation, status: UInt32) {
    current.releasing = true
    current.lifecycleTerminating = true
    if let alias = current.stage?.alias { clearCamera(alias) }
    if let display = current.response?.displayId { concealDisplay(display) }
    current.stage?.review?.close()
    current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
    watchCleanup(current)
    let settled: (UInt32) -> Void = { status in
      precondition(Thread.isMainThread)
      guard self.operation === current, current.releasing else { return }
      guard current.stage?.protectedRunning == true else {
        current.releasing = false
        self.finishRelease(current, status: status)
        return
      }
      self.cancelProtected { released in
        guard self.operation === current, current.releasing else { return }
        current.releasing = false
        self.finishRelease(current, status: released ? status : VaultStatusCode.internalError)
      }
    }
    guard status == VaultStatusCode.pending else { settled(status); return }
    if let token = current.terminalCancel {
      if let handoff = preparedHandoff { handoff.retire(token.value, nil, settled) }
      else { settled(terminalCancel(token.value)) }
    } else if let scan = current.stage?.scan { drainIntake(scan.value, settled) }
  }

  private func finishRelease(_ current: Operation, status: UInt32) {
    let waiting = current.pendingTermination
    current.pendingTermination = nil
    guard VaultNativeStatusTable.releasedStatuses.contains(status) else {
      hasCleanupFault = true; current.storageOwner.block()
      waiting?.completion(.failure(.storage))
      return
    }
    close(current)
    waiting?.completion(hasCleanupFault ? .failure(.storage) :
      .success(["version": 1, "id": current.id, "status": "closed"]))
  }

  enum RevocationCause: String { case capture, other }

  /// Capture can also retire the credential or unified parent synchronously.
  /// Notify the exact Flutter route before either parent can drop its round.
  func notifyPrivacyRevocation(cause: RevocationCause) {
    precondition(Thread.isMainThread)
    guard let current = operation, !current.privacyRevocationSent else { return }
    current.privacyRevocationSent = true
    event(envelope(current, phase: "revoked", result: ["cause": cause.rawValue]))
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation, !current.releasing else { return }
    current.abortedScan = nil
    if current.response?.framePending == true {
      current.lifecycleTerminating = true
      if let display = current.response?.displayId { concealDisplay(display) }
      current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
      watchCleanup(current)
      return
    }
    if let stage = current.stage,
       stage.phase == .preparing || stage.phase == .committing || stage.phase == .cancelling ||
         (stage.phase == .reviewing && stage.review == nil) ||
         stage.phase == .authorizing {
      current.lifecycleTerminating = true
      clearCamera(stage.alias)
      if let display = current.response?.displayId { concealDisplay(display) }
      current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
      rollbackPreparedOnExitIfReady(current, stage: stage)
      watchCleanup(current)
      return
    }
    let status = releaseOwner(current)
    if status == VaultStatusCode.pending, !hasCleanupFault { beginRelease(current, status: status); return }
    if !VaultNativeStatusTable.releasedStatuses.contains(status) {
      hasCleanupFault = true; current.storageOwner.block()
    }
    close(current)
  }

  private func terminateCurrent(_ failure: IOSVaultFailure) {
    guard let current = operation, !current.releasing else { return }
    if failure != .cancelled {
      event(envelope(current, phase: "error", result: errorResult(failure)))
    }
    terminateNow(current)
  }

  /// A replacement request is provisional until it produces a reviewed round
  /// or a replay response. Rejecting that stage restores an eligible predecessor;
  /// an expired predecessor is terminally retired instead.
  @discardableResult
  private func rollbackStage(
    _ current: Operation, stage: Stage, failure: IOSVaultFailure,
    drainAsynchronously: Bool = false
  ) -> Bool {
    guard operation === current, current.stage === stage, !current.releasing else { return true }
    if failure == .storage && stage.prepared == nil {
      hasCleanupFault = true; current.storageOwner.block()
      terminateCurrent(.storage); return operation !== current
    }
    guard stage.phase != .cancelling else { return true }
    endKeepAwake(current.id)
    if failure != .cancelled {
      event(envelope(current, phase: "error", result: errorResult(failure)))
    }
    clearCamera(stage.alias)
    stage.resumePreparation = nil
    stage.phase = .cancelling
    watchCleanup(current)
    var retainedOutcome: Bool?
    var terminalExitSettled = false
    func finish(_ status: UInt32) {
      precondition(Thread.isMainThread)
      guard self.operation === current, current.stage === stage,
            stage.phase == .cancelling else { return }
      guard stage.nativeCallbacks == 0 else {
        stage.cleanupReady = { finish(status) }
        return
      }
      let status: UInt32 = stage.cleanupFailed ? 9 : status
      if stage.lateAbortRetained == false { retainedOutcome = false }
      if VaultNativeStatusTable.detachedStatuses.contains(status),
         let handoff = self.preparedHandoff, !terminalExitSettled,
         current.lifecycleTerminating || current.pendingTermination != nil,
         let terminal = stage.prepared?.value.terminal_cancel ?? current.terminalCancel?.value {
        // Either exact terminal may own an unadopted replacement's closing
        // marker. Drain both on the worker before releasing the native owner.
        stage.nativeCallbacks += 1
        handoff.retire(terminal, current.terminalCancel?.value) { status in
          defer { self.finishPreparedCallback(stage) }
          terminalExitSettled = true; retainedOutcome = false
          finish(VaultNativeStatusTable.releasedStatuses.contains(status) ? 0 : 9)
        }
        return
      }
      let completion = stage.preparationCompletion
      stage.preparationCompletion = nil
      let cancelled = stage.cancelCompletion
      stage.cancelCompletion = nil
      let requestedId = stage.originalId ?? current.id
      func cancelledReply(_ retained: Bool) {
        if self.hasCleanupFault { cancelled?(.failure(.storage)) }
        else { cancelled?(.success(["version": 1, "id": requestedId, "status": "revoked", "retained": retained])) }
      }
      if status == VaultStatusCode.expired {
        self.close(current)
        completion?(.failure(.expired))
        cancelledReply(false)
        return
      }
      guard VaultNativeStatusTable.detachedStatuses.contains(status) else {
        self.hasCleanupFault = true
        stage.cleanupFailed = true
        current.storageOwner.block()
        let pending = current.pendingTermination
        current.pendingTermination = nil
        pending?.completion(.failure(.storage))
        completion?(.failure(.storage))
        cancelled?(.failure(.storage))
        return
      }

      stage.review?.close()
      if retainedOutcome == false {
        let pending = current.pendingTermination
        current.pendingTermination = nil
        self.close(current)
        if let pending {
          pending.completion(self.hasCleanupFault ? .failure(.storage) :
            .success(["version": 1, "id": pending.requestedId, "status": "closed"]))
        }
        completion?(.failure(self.hasCleanupFault ? .storage : failure)); cancelledReply(false)
        return
      }
      if current.lifecycleTerminating || current.pendingTermination != nil {
        self.terminateNow(current) { _ in cancelledReply(false) }
        completion?(.failure(.cancelled))
        return
      }
      current.stage = nil
      self.closeIfEmpty(current)
      self.settleCleanupWatchIfIdle()
      if let response = current.response, self.operation === current, current.storageOwner.isCurrent {
        current.abortedScan = (requestedId, stage.alias, response)
      }
      completion?(.failure(failure))
      cancelledReply(self.retainedAbortAssociation(current, id: requestedId, alias: stage.alias))
    }
    if let prepared = stage.prepared, let handoff = preparedHandoff {
      handoff.abort(prepared.value.candidate) { result in
        if (current.lifecycleTerminating || current.pendingTermination != nil),
           VaultNativeStatusTable.staleRoundStatuses.contains(result.status), result.retained == 0 {
          retainedOutcome = false
          finish(0); return
        }
        guard result.status == 0, result.retained <= 1,
              result.retained == 0 || (!stage.committed && current.response != nil) else {
          finish(9); return
        }
        retainedOutcome = result.retained == 1
        finish(0)
      }
      return true
    }
    if drainAsynchronously {
      drainIntake(stage.scan.value, finish)
      return true
    }
    let status = cancelIntake(stage.scan.value)
    if status == VaultStatusCode.pending {
      drainIntake(stage.scan.value, finish)
      return true
    }
    finish(status)
    return VaultNativeStatusTable.releasedStatuses.contains(status)
  }

  private func closeIfEmpty(_ current: Operation) {
    if current.stage == nil && current.response == nil { close(current) }
  }

  private func close(_ current: Operation) {
    guard operation === current else { return }
    if let alias = current.stage?.alias { clearCamera(alias) }
    if let display = current.response?.displayId { concealDisplay(display) }
    let pending = current.pendingTermination
    current.pendingTermination = nil
    current.stage?.review?.close(); current.response?.frameFence.close(); current.response?.metadata?.close()
    current.stage = nil; current.response = nil; current.terminalCancel = nil
    current.abortedScan = nil
    operation = nil
    cleanupWatch.settle()
    endKeepAwake(current.id)
    current.storageOwner.close()
    pending?.completion(.failure(.cancelled))
  }

  func envelope(_ current: Operation, phase: String, result: [String: Any]) -> [String: Any] {
    ["version": 1, "kind": "sharedSpend", "id": current.id, "phase": phase, "result": result]
  }
  private func errorCode(_ failure: IOSVaultFailure) -> String {
    if let cause = failure.rustRefusalCause { return cause }
    switch failure {
    case .inactive: return "inactive"
    case .busy: return "busy"
    case .cancelled: return "cancelled"
    case .expired: return "expired"
    case .denied: return "denied"
    case .unavailable: return "unavailable"
    case .biometricPolicyChangedFaceID: return "biometric_policy_changed_face_id"
    case .biometricPolicyChangedTouchID: return "biometric_policy_changed_touch_id"
    case .biometricPolicyChangedOpticID: return "biometric_policy_changed_optic_id"
    case .biometricPolicyChangedBiometrics: return "biometric_policy_changed_biometrics"
    case .storage: return "storage"
    default: return "native"
    }
  }
  private func errorResult(_ failure: IOSVaultFailure) -> [String: Any] {
    if failure.nativeStatus != nil { return failure.signingErrorResult }
    return ["code": errorCode(failure)]
  }
  static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }
  static func validResponse(_ response: VaultRoundResponseHandle) -> Bool {
    nonzero(response.display) && nonzero(response.acknowledgement)
  }
}
