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
  typealias DrainIntake = (VaultNativeToken, TimeInterval, @escaping (UInt32) -> Void) -> Void
  typealias Review = (VaultNativeToken, TimeInterval, IOSVaultStorageGate.Owner,
                      @escaping (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void) -> Void
  typealias Finish = (VaultNativeToken, [UInt8], [String: Any]?, IOSVaultStorageGate.Owner,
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
    let commit: (VaultNativeToken, [UInt8], TimeInterval, IOSVaultStorageGate.Owner,
                 @escaping (VaultRoundCommitResult) -> Void) -> Void
    let state: (VaultNativeToken, TimeInterval, @escaping (VaultRoundCommitResult) -> Void) -> Void
    let abort: (VaultNativeToken, TimeInterval, @escaping (VaultRoundAbortResult) -> Void) -> Void
    let retire: (VaultNativeToken, VaultNativeToken?, TimeInterval, @escaping (UInt32) -> Void) -> Void
  }

  private enum Phase: Equatable {
    case scanning, awaitingCameraStop, awaitingHidden, preparing, committing, reviewing, authorizing, cancelling
  }
  private final class Stage {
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
    var prepared: IOSNativeHandle<VaultRoundPreparedResult>?
    var committed = false
    var originalId: String?
    var replacementId: String?
    var cancelCompletion: ((Result<[String: Any], IOSVaultFailure>) -> Void)?
    var actionDeadline: TimeInterval?
    var cleanupDeadline: TimeInterval?
    var nativeCallbacks = 0
    var cleanupReady: (() -> Void)?
    var cleanupFailed = false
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
  private final class Response {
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
  private final class Operation {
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
    var privacyRevocationSent = false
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
  private let clearCamera: (String) -> Void
  private let makeAlias: () -> String?
  private let concealDisplay: (String) -> Void
  private let endKeepAwake: (String) -> Void
  private let event: Event
  private let workEffects: IOSPrivateWorkEffects
  private let retireRoot: (IOSVaultStorageGate.Owner) -> Void
  private var operation: Operation?
  private(set) var hasCleanupFault = false

  init(workEffects: IOSPrivateWorkEffects, retireRoot: @escaping (IOSVaultStorageGate.Owner) -> Void,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       foreground: @escaping () -> Bool, acknowledge: @escaping Acknowledge,
       review: @escaping Review, finish: @escaping Finish, redisplay: @escaping Redisplay,
       frame: @escaping Frame,
       cancelIntake: @escaping (VaultNativeToken) -> UInt32,
       drainIntake: DrainIntake? = nil,
       concealRequest: @escaping (VaultNativeToken) -> UInt32,
       terminalCancel: @escaping (VaultNativeToken) -> UInt32,
       clearCamera: @escaping (String) -> Void,
       makeAlias: @escaping () -> String? = IOSSharedSpendBytes.randomAlias,
       concealDisplay: @escaping (String) -> Void = { _ in },
       endKeepAwake: @escaping (String) -> Void = { _ in },
       event: @escaping Event, preparedHandoff: PreparedHandoff? = nil) {
    self.now = now; self.foreground = foreground; self.acknowledge = acknowledge
    self.review = review; finishProtected = finish; redisplayProtected = redisplay; fetchFrame = frame
    self.cancelIntake = cancelIntake; self.concealRequest = concealRequest
    self.drainIntake = drainIntake ?? { token, _, completion in completion(cancelIntake(token)) }
    self.terminalCancel = terminalCancel; self.clearCamera = clearCamera
    self.makeAlias = makeAlias; self.concealDisplay = concealDisplay
    self.endKeepAwake = endKeepAwake; self.event = event
    self.workEffects = workEffects; self.retireRoot = retireRoot
    self.preparedHandoff = preparedHandoff
  }

  var hasOwner: Bool { operation != nil }
  func ownsResponse(id: String, displayId: String) -> Bool {
    operation?.id == id && operation?.response?.displayId == displayId
  }
  func activateKeepAwake(id: String, begin: (String) -> Bool) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else { return false }
    guard current.stage?.phase == .scanning else { return true }
    return begin(id)
  }

  func restoreKeepAwake(begin: (String) -> Bool) {
    precondition(Thread.isMainThread)
    guard !hasCleanupFault, let current = operation, let stage = current.stage,
          allowsCamera(stage.alias) else { return }
    _ = begin(current.id)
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
    guard current.storageOwner.privateWork?.live == true else { return false }
    return current.response?.framePending != true && current.id == id && current.stage == nil &&
      current.response != nil
  }
  func reusableStorageOwner(id: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.id == id, current.stage == nil,
          current.response != nil,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }

  func adopt(id: String, begin: VaultRoundScanResult,
             storageOwner: IOSVaultStorageGate.Owner) -> Result<Adoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = Self.nonzero(begin.scan)
    if begin.status == 9 {
      hasCleanupFault = true; storageOwner.block()
      if nonzero { _ = cancelIntake(begin.scan) }
      if operation == nil { storageOwner.close() } else { terminateCurrent(.storage) }
      return .failure(.storage)
    }
    guard begin.status == 0, nonzero, begin.unique_fragments == 0,
          begin.expected_fragments == 0, [UInt32(0), 4].contains(begin.frame_state) else {
      if nonzero { _ = cancelIntake(begin.scan) }
      if operation == nil { storageOwner.close() }
      return .failure(begin.status == 4 ? .busy : begin.status == 7 ? .unavailable : .native)
    }
    let replacementCandidate = begin.frame_state == 4
    if replacementCandidate && operation?.response == nil {
      let released = [UInt32(0), 2, 5].contains(cancelIntake(begin.scan))
      if !released {
        hasCleanupFault = true
        operation?.storageOwner.block()
      }
      if operation == nil { storageOwner.close() }
      return .failure(released ? .native : .storage)
    }
    guard foreground(), !hasCleanupFault, canStart(id: id),
          let alias = makeAlias(), IOSSharedSpendBytes.isDigest(alias) else {
      let released = [UInt32(0), 2, 5].contains(cancelIntake(begin.scan))
      if !released { hasCleanupFault = true; storageOwner.block() }
      if operation == nil { storageOwner.close() }
      return .failure(operation == nil ? .inactive : .busy)
    }
    let current: Operation
    if let existing = operation {
      guard existing.storageOwner === storageOwner else {
        _ = cancelIntake(begin.scan); return .failure(.storage)
      }
      current = existing
    } else {
      current = Operation(id: id, storageOwner: storageOwner)
      operation = current
    }
    // Retain only the native predecessor for explicit rollback or replay.
    if let response = current.response {
      response.frameFence.close()
      if let displayId = response.displayId { concealDisplay(displayId) }
      response.metadata?.close()
      response.metadata = nil
      response.displayId = nil
    }
    current.stage = Stage(
      alias: alias, scan: begin.scan,
      replacementCandidate: replacementCandidate)
    current.stage?.originalId = id
    current.abortedScan = nil
    if storageOwner.privateWork == nil && workEffects.bind(VAULT_WORK_SIGNING_ROUND, root: storageOwner,
      protect: { [weak self, weak storageOwner] in
        self?.hasCleanupFault = true
        if let storageOwner { storageOwner.block(); self?.retireRoot(storageOwner) }
      },
      retire: { [weak self, weak storageOwner] _ in if let storageOwner { self?.retireRoot(storageOwner) } }) == nil {
      _ = rollbackStage(current, stage: current.stage!, failure: .busy)
      return .failure(hasCleanupFault ? .storage : .busy)
    }
    return .success(Adoption(
      handle: alias, replacementCandidate: replacementCandidate))
  }

  func adoptUnified(
    id: String,
    result: VaultRoundScanResult,
    storageOwner: IOSVaultStorageGate.Owner,
    selectedHandle alias: String,
    stopped: IOSUnifiedCaptureStop?,
    registerCamera: (String) -> Bool,
    cameraStoppedNative: (VaultNativeToken) -> VaultRoundHiddenResult
  ) -> Result<UnifiedAdoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = Self.nonzero(result.scan)
    let isProgress = result.status == 4 && [UInt32(1), 2].contains(result.frame_state)
    let isReady = result.status == 0 && result.frame_state == 3
    guard nonzero, isProgress || isReady,
          (1...UInt32(IOSSigningRoundLimits.requestUniqueFragments)).contains(result.unique_fragments),
          (1...UInt32(IOSSigningRoundLimits.requestSourceParts)).contains(result.expected_fragments) else {
      if result.status == 9 { hasCleanupFault = true; storageOwner.block() }
      if nonzero, ![UInt32(0), 2, 5].contains(cancelIntake(result.scan)) {
        hasCleanupFault = true; storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : (result.status == 5 ? .expired : .native))
    }

    guard operation == nil, foreground(), !hasCleanupFault, storageOwner.isCurrent,
          storageOwner.privateWork?.kind == VAULT_WORK_UNIFIED_SCAN, storageOwner.privateWork?.live == true,
          IOSSharedSpendBytes.isDigest(alias),
          alias != stopped?.handle else {
      if ![UInt32(0), 2, 5].contains(cancelIntake(result.scan)) {
        hasCleanupFault = true; storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : .busy)
    }
    let current = Operation(id: id, storageOwner: storageOwner)
    let stage = Stage(
      alias: alias, scan: result.scan,
      replacementCandidate: false)
    stage.originalId = id
    current.stage = stage
    operation = current
    let state: String
    if isProgress {
      if let stopped {
        guard stopped.claim(selectedHandle: alias), registerCamera(alias) else {
          _ = rollbackStage(current, stage: stage, failure: .native)
          return .failure(hasCleanupFault ? .storage : .native)
        }
      }
      state = "scanning"
    } else {
      guard let stopped else {
        _ = rollbackStage(current, stage: stage, failure: .native)
        return .failure(hasCleanupFault ? .storage : .native)
      }
      stage.phase = .awaitingCameraStop
      var hidden = cameraStoppedNative(result.scan)
      defer { withUnsafeMutableBytes(of: &hidden) { IOSSharedSpendBytes.erase($0) } }
      guard cameraStopped(
        handle: alias, result: hidden,
        completeCamera: { stopped.claim(selectedHandle: alias) }, emitEvent: false) else {
        return .failure(hasCleanupFault ? .storage : .native)
      }
      state = "scanReady"
    }
    return .success(UnifiedAdoption(
      session: [
        "version": 1, "id": id, "handle": alias, "phase": "scanning",
        "signingRound": true,
        "replacementCandidate": false,
      ],
      requestState: state))
  }

  func prepareUnifiedHandle() -> String? {
    precondition(Thread.isMainThread)
    guard operation == nil, let alias = makeAlias(),
          IOSSharedSpendBytes.isDigest(alias) else { return nil }
    return alias
  }

  func ownsHandle(_ alias: String) -> Bool { operation?.stage?.alias == alias }
  func ownsScanCancellation(id: String, handle alias: String) -> Bool {
    guard let current = operation, let stage = current.stage else { return false }
    return stage.alias == alias && (stage.originalId ?? current.id) == id
  }
  func id(for alias: String) -> String? { operation?.stage?.alias == alias ? operation?.id : nil }
  func token(for alias: String) -> VaultNativeToken? { operation?.stage?.alias == alias ? operation?.stage?.scan.value : nil }
  func storageOwner(for alias: String) -> IOSVaultStorageGate.Owner? {
    guard let current = operation, current.stage?.alias == alias,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func previewFailed(id: String, handle: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase != .authorizing else { return }
    _ = rollbackStage(current, stage: stage, failure: .unavailable,
                      drainAsynchronously: stage.phase == .preparing)
  }

  func reviewScanAlias(id: String, reviewId: String) -> String? {
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.reviewId == reviewId else { return nil }
    return stage.alias
  }

  func isPresentationReady(id: String, handle: String) -> Bool {
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase == .reviewing, stage.review != nil,
          current.storageOwner.isCurrent, current.storageOwner.privateWork?.live == true,
          foreground() else { return false }
    return true
  }

  func allowsCamera(_ alias: String) -> Bool {
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning,
          foreground(), current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return true
  }

  /// A live scanning stage stays paused across transient inactivity.
  func canPauseCamera(_ alias: String) -> Bool {
    guard !hasCleanupFault, let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning, current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return true
  }

  func acceptFrame(_ result: VaultRoundScanResult, handle alias: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning else { return nil }
    if result.status == 9 {
      hasCleanupFault = true
      current.storageOwner.block()
      terminateCurrent(.storage)
      return nil
    }
    if let failure = IOSVaultFailure.requestRefusal(result.status) {
      let canonical = Self.zero(result.scan) && result.unique_fragments == 0 &&
        result.expected_fragments == 0 && result.frame_state == 0

      rollbackStage(current, stage: stage, failure: canonical ? failure : .native)
      return nil
    }
    guard foreground(), current.storageOwner.isCurrent else {
      terminateCurrent(.cancelled); return nil
    }
    if result.status == 5 { terminateCurrent(.expired); return nil }
    guard result.status == 0 || result.status == 4 else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard IOSSharedSpendBytes.sameToken(result.scan, stage.scan.value) else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard (1...UInt32(IOSSigningRoundLimits.requestUniqueFragments)).contains(result.unique_fragments),
          (1...UInt32(IOSSigningRoundLimits.requestSourceParts)).contains(result.expected_fragments) else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    let isProgress = result.status == 4 && [UInt32(1), 2].contains(result.frame_state)
    let isReady = result.status == 0 && result.frame_state == 3
    guard isProgress || isReady else {
      rollbackStage(current, stage: stage, failure: .native); return nil
    }
    if isProgress {

      let progress: [String: Any] = [
        "uniqueFragments": result.unique_fragments,
        "expectedFragments": result.expected_fragments,
      ]
      event(envelope(current, phase: "scanProgress", result: progress))
      return ["ok": true, "handle": alias, "status": "incomplete"]
        .merging(progress) { old, _ in old }
    }
    if isReady {
      stage.finalProgress = .init(unique: result.unique_fragments, expected: result.expected_fragments)
      stage.phase = .awaitingCameraStop
      return ["ok": true, "handle": alias, "status": "sharedSpendAccepted"]
    }
    rollbackStage(current, stage: stage, failure: .native)
    return nil
  }

  // The Flutter scanReady payload carries only the handle.
  func readyProgress(id: String, handle: String) -> IOSSelectedScanMailbox.Progress? {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase == .awaitingHidden else { return nil }
    return stage.finalProgress
  }

  func cameraStopped(handle alias: String, result: VaultRoundHiddenResult,
                     completeCamera: () -> Bool, emitEvent: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .awaitingCameraStop else { return false }
    guard result.status == 0, Self.nonzero(result.hidden) else {
      if result.status == 9 {
        hasCleanupFault = true; current.storageOwner.block(); terminateCurrent(.storage)
      } else if result.status == 5 {
        terminateCurrent(.expired)
      }
      else { rollbackStage(current, stage: stage, failure: .native) }
      return false
    }
    guard completeCamera(), foreground(), current.storageOwner.isCurrent else {
      terminateCurrent(.cancelled)
      return false
    }
    stage.hidden = IOSNativeHandle(result.hidden)
    stage.phase = .awaitingHidden

    if emitEvent {
      event(envelope(current, phase: "scanReady", result: ["handle": alias]))
    }
    return true
  }

  func acknowledgeHidden(id: String, handle alias: String,
                         completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.alias == alias, stage.phase == .awaitingHidden, let hidden = stage.hidden else {
      completion(.failure(operation == nil ? .cancelled : .busy)); return
    }
    guard foreground(), current.storageOwner.isCurrent else {
      completion(.failure(.cancelled)); terminateCurrent(.cancelled); return
    }
    endKeepAwake(current.id)
    stage.phase = .preparing
    stage.preparationCompletion = completion
    let receive: (VaultRoundHiddenAcknowledgeResult) -> Void = { result in
      var native = result
      defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
      guard self.operation === current, current.stage === stage else { return }
      if stage.phase == .cancelling { return }
      guard stage.phase == .preparing else { return }
      if current.lifecycleTerminating {
        if stage.prepared != nil {
          self.rollbackStage(current, stage: stage, failure: .cancelled, drainAsynchronously: true)
          return
        }
        if native.status == 0, [UInt32(1), 3].contains(native.outcome),
           Self.nonzero(native.terminal_cancel) {
          current.terminalCancel = IOSNativeHandle(native.terminal_cancel)
        }
        _ = self.terminateNow(current)
        completion(.failure(.cancelled))
        return
      }
      guard native.status == 0 else {
        let failure: IOSVaultFailure
        switch native.status {
        case 5: failure = .expired
        case 9: failure = .storage
        case 11: failure = .rustStatus(native.status)
        case 1, 3, 8, 13, 19, 20, 22, 23, 26, 27, 28, 29, 30, 31, 32, 33:
          let canonical = native.outcome == 0 && Self.zero(native.review) &&
            Self.zero(native.request_retire) && Self.zero(native.terminal_cancel) &&
            Self.zero(native.response.display) && Self.zero(native.response.acknowledgement)
          failure = canonical ? (IOSVaultFailure.requestRefusal(native.status) ?? .native) : .native
        case 21:
          let canonical = native.outcome == 0 && Self.zero(native.review) &&
            Self.zero(native.request_retire) && Self.zero(native.terminal_cancel) &&
            Self.zero(native.response.display) && Self.zero(native.response.acknowledgement)
          failure = canonical ? .rustStatus(native.status) : .native
        default: failure = .native
        }
        if failure == .storage {
          self.hasCleanupFault = true; current.storageOwner.block()
          completion(.failure(failure)); self.terminateCurrent(failure)
        } else if failure == .expired { completion(.failure(failure)); self.terminateCurrent(failure) }
        else { self.rollbackStage(current, stage: stage, failure: failure) }
        return
      }
      guard native.outcome == 1 && !stage.replacementCandidate ||
        native.outcome == 2 && stage.replacementCandidate && current.response != nil ||
        native.outcome == 3 && stage.replacementCandidate else {
        self.rollbackStage(current, stage: stage, failure: .native)
        return
      }
      if native.outcome == 2 {
        guard Self.zero(native.review), Self.zero(native.request_retire), Self.zero(native.terminal_cancel),
              Self.validResponse(native.response),
              let predecessor = current.response,
              Self.same(native.response, predecessor.handle.value) else {
          completion(.failure(.native)); self.terminateCurrent(.native); return
        }
        guard let actionDeadline = IOSProtectedAction.deadline(now: self.now()) else {
          completion(.failure(.expired)); self.terminateCurrent(.expired); return
        }
        stage.nativeCallbacks += 1
        var redisplayPending = true
        self.redisplayProtected(
          native.response, actionDeadline, current.storageOwner, predecessor.diagnostics
        ) { result in
          guard redisplayPending else {
            if case .success(let metadata) = result { metadata.close() }
            return
          }
          redisplayPending = false
          defer { self.finishPreparedCallback(stage) }
          guard self.operation === current, current.stage === stage, stage.phase == .preparing else {
            if case .success(let metadata) = result { metadata.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let metadata) = result { metadata.close() }
            _ = self.terminateNow(current)
            completion(.failure(.cancelled))
            return
          }
          switch result {
          case .failure(let failure):
            predecessor.diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.terminateCurrent(failure)
          case .success(let metadata):

            if metadata.identity != predecessor.metadataIdentity {
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            guard let displayId = self.makeAlias() else {
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            current.nativeOperationId = metadata.operationId
            if let display = current.response?.displayId { self.concealDisplay(display) }
            current.response?.frameFence.close(); current.response?.metadata?.close()
            current.response = Response(
              handle: IOSNativeHandle(predecessor.handle.value), metadata: metadata, displayId: displayId,
              diagnostics: predecessor.diagnostics)
            current.stage = nil
            if let pending = current.pendingTermination {
              current.pendingTermination = nil
              let outcome = self.terminateNow(current)
              pending.completion(outcome)
              completion(.failure(.cancelled))
              return
            }
            var descriptor = self.responseDescriptor(
              current, displayId: displayId, metadata: metadata.identity, outcome: "replay")
            descriptor["id"] = id
            descriptor["ownerId"] = current.id
            completion(.success(descriptor))
          }
        }
        return
      }
      guard [UInt32(1), 3].contains(native.outcome),
            Self.nonzero(native.review), Self.nonzero(native.request_retire),
            Self.nonzero(native.terminal_cancel), !Self.validResponse(native.response) else {
        completion(.failure(.native)); self.terminateCurrent(.native); return
      }
      stage.reviewToken = IOSNativeHandle(native.review)
      stage.requestRetire = IOSNativeHandle(native.request_retire)
      if stage.prepared == nil { current.terminalCancel = IOSNativeHandle(native.terminal_cancel) }
      stage.phase = stage.prepared == nil ? .reviewing : .preparing
      guard let actionDeadline = IOSProtectedAction.deadline(now: self.now()) else {
        completion(.failure(.expired)); self.terminateCurrent(.expired); return
      }
      stage.actionDeadline = actionDeadline
      let replacement = native.outcome == 3
      let read: Review = { token, deadline, owner, done in
        if let prepared = stage.prepared, let handoff = self.preparedHandoff {
          handoff.review(prepared.value, deadline, owner, done)
        } else { self.review(token, deadline, owner, done) }
      }
      let preparedRead = stage.prepared != nil
      if preparedRead { stage.nativeCallbacks += 1 }
      var readPending = true
      read(native.review, actionDeadline, current.storageOwner) { result in
        guard readPending else { return }
        readPending = false
        defer { if preparedRead { self.finishPreparedCallback(stage) } }
        guard self.operation === current, current.stage === stage,
              stage.phase == (stage.prepared == nil ? .reviewing : .preparing) else {
          if case .success(let review) = result { review.close() }
          return
        }
        switch result {
        case .failure(let failure):
          if stage.prepared != nil { self.rollbackStage(current, stage: stage, failure: failure) }
          else { completion(.failure(failure)); self.terminateCurrent(failure) }
        case .success(let review):

          if stage.prepared != nil {
            self.commitDecodedReview(review, current: current, stage: stage, replacement: replacement)
            return
          }

          guard let reviewId = self.makeAlias() else {
            review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
          }
          let priorNativeId = current.nativeOperationId
          guard replacement == (priorNativeId != nil && priorNativeId != review.operationId) else {
            review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
          }
          let ownerId: String
          if replacement {
            guard let replacementId = self.makeAlias() else {
              review.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            current.id = replacementId
            ownerId = replacementId
          } else {
            ownerId = current.id
          }
          current.nativeOperationId = review.operationId
          if let display = current.response?.displayId { self.concealDisplay(display) }
          current.response?.frameFence.close(); current.response?.metadata?.close()
          current.response = nil
          stage.review = review; stage.reviewId = reviewId
          if let pending = current.pendingTermination {
            current.pendingTermination = nil
            if pending.requestedId != current.id {
              pending.completion(.success(["version": 1, "id": pending.requestedId, "status": "absent"]))
            } else {
              let outcome = self.terminateNow(current)
              pending.completion(outcome)
              completion(.failure(.cancelled))
              return
            }
          }
          if current.lifecycleTerminating {
            _ = self.terminateNow(current); completion(.failure(.cancelled)); return
          }

          completion(.success([
            "version": 1, "outcome": replacement ? "replaced" : "reviewed",
            "id": id, "ownerId": ownerId,
            "phase": "reviewing", "reviewId": reviewId,
            "binding": review.bindingHex, "review": review.review,
          ]))
        }
      }
    }
    if let handoff = preparedHandoff {
      stage.originalId = id
      stage.nativeCallbacks += 1
      var preparePending = true
      handoff.prepare(hidden.value) { result in
        guard preparePending else { return }
        preparePending = false
        defer { self.finishPreparedCallback(stage) }
        var prepared = result
        defer { withUnsafeMutableBytes(of: &prepared) { IOSSharedSpendBytes.erase($0) } }
        guard self.operation === current, current.stage === stage, stage.phase == .preparing else {
          if prepared.status == 0, Self.nonzero(prepared.candidate) {
            stage.nativeCallbacks += 1
            if stage.cleanupDeadline == nil { stage.cleanupDeadline = self.now() + IOSProtectedAction.seconds }
            var abortPending = true
            handoff.abort(prepared.candidate, stage.cleanupDeadline!) { result in
              guard abortPending else { return }; abortPending = false
              // A late candidate still owns cleanup. Do not discard its receipt
              // while a camera/refusal cancellation is waiting for the worker.
              if result.status == 0, result.retained <= 1,
                 result.retained == 0 || (!stage.committed && current.response != nil) {
                stage.lateAbortRetained = result.retained == 1
              } else if (current.lifecycleTerminating || current.pendingTermination != nil),
                        [UInt32(2), 5, 15].contains(result.status), result.retained == 0 {
                stage.lateAbortRetained = false
              } else {
                stage.cleanupFailed = true
                self.hasCleanupFault = true
                current.storageOwner.block()
              }
              self.finishPreparedCallback(stage)
            }
          }
          return
        }
        var mapped = VaultRoundHiddenAcknowledgeResult()
        mapped.status = prepared.status; mapped.outcome = prepared.outcome
        mapped.review = prepared.candidate; mapped.request_retire = prepared.request_retire
        mapped.terminal_cancel = prepared.terminal_cancel; mapped.response = prepared.response
        defer { withUnsafeMutableBytes(of: &mapped) { IOSSharedSpendBytes.erase($0) } }
        if prepared.status == 0, [UInt32(1), 3].contains(prepared.outcome) {
          guard Self.nonzero(prepared.candidate) else {
            self.rollbackStage(current, stage: stage, failure: .native); return
          }
          stage.prepared = IOSNativeHandle(prepared)
          guard Self.nonzero(prepared.request_retire), Self.nonzero(prepared.terminal_cancel),
                Self.zero(prepared.response.display), Self.zero(prepared.response.acknowledgement),
                prepared.review_bytes > 0,
                Int(prepared.review_bytes) <= IOSSigningRoundLimits.maximumReviewBytes else {
            self.rollbackStage(current, stage: stage, failure: .native); return
          }
        } else {
          guard withUnsafeBytes(of: prepared.review_binding, { $0.allSatisfy { $0 == 0 } }),
                prepared.review_bytes == 0 else {
            self.rollbackStage(current, stage: stage, failure: .native); return
          }
        }
        receive(mapped)
      }
    } else { acknowledge(hidden.value, receive) }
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
    guard operation === current, current.stage === stage, stage.phase == .committing,
          stage.prepared != nil, stage.nativeCallbacks == 0,
          current.lifecycleTerminating || current.pendingTermination != nil else { return }
    rollbackStage(current, stage: stage, failure: .cancelled)
  }

  private func commitDecodedReview(
    _ review: IOSSigningRoundReview, current: Operation, stage: Stage, replacement: Bool
  ) {
    guard let prepared = stage.prepared, let handoff = preparedHandoff else {
      review.close(); return
    }
    let candidate = prepared.value
    let binding = withUnsafeBytes(of: candidate.review_binding) { Array($0) }
    guard let deadline = stage.actionDeadline, now() < deadline else {
      review.close(); rollbackStage(current, stage: stage, failure: .expired); return
    }
    guard review.binding == binding, foreground(), current.storageOwner.isCurrent,
          !current.lifecycleTerminating, current.pendingTermination == nil else {
      review.close(); rollbackStage(current, stage: stage, failure: .cancelled); return
    }
    guard review.pinSigningDetail != nil else {
      review.close(); rollbackStage(current, stage: stage, failure: .native); return
    }
    guard let reviewId = makeAlias(), IOSSharedSpendBytes.isDigest(reviewId),
          replacement == (current.nativeOperationId != nil && current.nativeOperationId != review.operationId) else {
      review.close(); rollbackStage(current, stage: stage, failure: .native); return
    }
    let ownerId: String
    if replacement {
      guard let alias = makeAlias(), IOSSharedSpendBytes.isDigest(alias), alias != current.id else {
        review.close(); rollbackStage(current, stage: stage, failure: .native); return
      }
      ownerId = alias
      stage.replacementId = alias
    } else { ownerId = current.id }
    // Reserve every local object/alias and the reply before the irreversible step.
    stage.review = review; stage.reviewId = reviewId; stage.phase = .committing
    let reply: [String: Any] = [
      "version": 1, "outcome": replacement ? "replaced" : "reviewed",
      "id": current.id, "ownerId": ownerId, "phase": "reviewing", "reviewId": reviewId,
      "binding": review.bindingHex, "review": review.review,
    ]
    func valid(_ receipt: VaultRoundCommitResult) -> Bool {
      receipt.status == 0 && receipt.state == 2 && Self.nonzero(receipt.review) &&
        IOSSharedSpendBytes.sameToken(receipt.request_retire, candidate.request_retire) &&
        IOSSharedSpendBytes.sameToken(receipt.terminal_cancel, candidate.terminal_cancel)
    }
    func resolve(_ receipt: VaultRoundCommitResult, queried: Bool) {
      guard self.operation === current, current.stage === stage, stage.phase == .committing else { return }
      if !queried, receipt.status != 0, receipt.state == 0,
         Self.zero(receipt.review), Self.zero(receipt.request_retire), Self.zero(receipt.terminal_cancel) {
        // The ABI's canonical error establishes refusal. A later state query
        // cannot turn that refusal into authority to publish or replace.
        let failure: IOSVaultFailure
        switch receipt.status {
        case 2, 6: failure = .cancelled
        case 5: failure = .expired
        default: failure = IOSVaultFailure.ownerFailure(receipt.status) ?? .native
        }
        if failure == .storage { self.hasCleanupFault = true; current.storageOwner.block() }
        self.rollbackStage(current, stage: stage, failure: failure)
        return
      }
      if valid(receipt) {
        stage.committed = true
        guard self.now() < deadline else {
          self.rollbackStage(current, stage: stage, failure: .expired); return
        }
        guard self.foreground(), current.storageOwner.isCurrent,
              !current.lifecycleTerminating, current.pendingTermination == nil else {
          self.rollbackStage(current, stage: stage, failure: .cancelled); return
        }
        stage.reviewToken?.close(); stage.requestRetire?.close()
        stage.reviewToken = IOSNativeHandle(receipt.review)
        stage.requestRetire = IOSNativeHandle(receipt.request_retire)
        current.terminalCancel = IOSNativeHandle(receipt.terminal_cancel)
        current.id = ownerId; current.nativeOperationId = review.operationId
        if let display = current.response?.displayId { self.concealDisplay(display) }
        current.response?.frameFence.close(); current.response?.metadata?.close()
        current.response = nil
        stage.phase = .reviewing
        let completion = stage.preparationCompletion
        stage.preparationCompletion = nil
        completion?(.success(reply))
      } else if !queried {
        // A malformed/lost result does not establish whether commit happened.
        // Query the exact candidate once; never resubmit commit.
        if stage.cleanupDeadline == nil { stage.cleanupDeadline = self.now() + IOSProtectedAction.seconds }
        stage.nativeCallbacks += 1
        var statePending = true
        handoff.state(candidate.candidate, stage.cleanupDeadline!) {
          guard statePending else { return }; statePending = false
          defer { self.finishPreparedCallback(stage) }
          resolve($0, queried: true)
        }
      } else if receipt.status == 0, [UInt32(1), 3, 4].contains(receipt.state),
                Self.zero(receipt.review), Self.zero(receipt.request_retire), Self.zero(receipt.terminal_cancel) {
        self.rollbackStage(current, stage: stage, failure: .native)
      } else if current.lifecycleTerminating || current.pendingTermination != nil {
        self.rollbackStage(current, stage: stage, failure: .cancelled)
      } else {
        // Unknown cleanup cannot admit another owner or offer an old response.
        self.hasCleanupFault = true; current.storageOwner.block()
        let completion = stage.preparationCompletion
        stage.preparationCompletion = nil
        completion?(.failure(.storage))
      }
    }
    stage.nativeCallbacks += 1
    var commitPending = true
    handoff.commit(candidate.candidate, binding, deadline, current.storageOwner) {
      guard commitPending else { return }; commitPending = false
      defer { self.finishPreparedCallback(stage) }
      resolve($0, queried: false)
    }
  }

  func finish(id: String, reviewId: String, binding: String,
              admitted: @escaping () -> Void = {},
              refused: @escaping () -> Void = {},
              completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.phase == .reviewing, stage.reviewId == reviewId,
          let review = stage.review, review.bindingHex == binding,
          let reviewToken = stage.reviewToken else {
      completion(.failure(operation == nil ? .cancelled : .native)); return
    }
    let diagnostics = IOSPhraseDiagnosticTrace(signing: true)
    stage.diagnostics = diagnostics
    guard foreground(), current.storageOwner.isCurrent else {
      diagnostics.mark("signing-admission")
      diagnostics.fail("cancelled")
      completion(.failure(.cancelled)); terminateCurrent(.cancelled); return
    }
    // Matching approval arguments acknowledge delivery. The camera's original
    // scan alias no longer has authority over this review or later signing work.
    stage.prepared?.close(); stage.prepared = nil
    stage.originalId = nil; stage.replacementId = nil
    var protectedAdmitted = false
    finishProtected(reviewToken.value, review.binding, review.pinSigningDetail, current.storageOwner, diagnostics, {
      guard self.operation === current, current.stage === stage, stage.phase == .reviewing,
            !protectedAdmitted else { return }
      protectedAdmitted = true
      stage.phase = .authorizing
      admitted()
    }) { result in
      guard self.operation === current, current.stage === stage,
            stage.phase == (protectedAdmitted ? .authorizing : .reviewing) else { return }
      // Select the legacy terminal reply without granting a protected read.
      if !protectedAdmitted, case .failure = result { refused() }
      if current.lifecycleTerminating {
        _ = self.terminateNow(current); completion(.failure(.cancelled)); return
      }
      if !protectedAdmitted {
        if case .approvalLeaseExpired = result {
          // Keep the exact review owner for cancelSharedSpendReview. That
          // request concealment, rather than terminal cancel, preserves a
          // previously accepted round while Dart presents ordinary expiry.
          diagnostics.fail("expired")
          completion(.failure(.expired)); return
        }
        if case .success = result {
          completion(.failure(.native)); self.terminateCurrent(.native); return
        }
      }
      switch result {
      case .approvalLeaseExpired:
        completion(.failure(.native)); self.terminateCurrent(.native)
      case .failure(let failure):
        diagnostics.fail(failure.diagnosticReason)
        if failure == .cancelled {
          guard self.foreground(), current.storageOwner.isCurrent else {
            let terminalFailure: IOSVaultFailure = current.storageOwner.isCurrent ? .cancelled : .storage
            completion(.failure(terminalFailure)); self.terminateCurrent(terminalFailure)
            return
          }
          stage.phase = .reviewing
          completion(.failure(failure))
        } else {
          completion(.failure(failure)); self.terminateCurrent(failure)
        }
      case .success(let response):
        let responseOwner = IOSNativeHandle(response)
        guard let redisplayDeadline = IOSProtectedAction.deadline(now: self.now()) else {
          diagnostics.mark("signing-lifetime")
          diagnostics.fail("expired", nativeStatus: 0)
          completion(.failure(.expired)); self.terminateCurrent(.expired); return
        }
        self.redisplayProtected(response, redisplayDeadline, current.storageOwner, diagnostics) { displayed in
          guard self.operation === current, current.stage === stage else {
            if case .success(let frames) = displayed { frames.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let metadata) = displayed { metadata.close() }
            _ = self.terminateNow(current); completion(.failure(.cancelled)); return
          }
          switch displayed {
          case .failure(let failure):
            diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.terminateCurrent(failure)
          case .success(let metadata):

            guard metadata.matches(review) else {
              diagnostics.mark("signing-metadata-match")
              diagnostics.fail("native", nativeStatus: 0)
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundCoordinatorReject("operationMismatch")
              #endif
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            guard let displayId = self.makeAlias() else {
              diagnostics.mark("signing-admission")
              diagnostics.fail("native", nativeStatus: 0)
              metadata.close(); completion(.failure(.native)); self.terminateCurrent(.native); return
            }
            stage.review?.close(); stage.review = nil
            current.stage = nil
            current.response = Response(handle: responseOwner, metadata: metadata, displayId: displayId,
                                        diagnostics: diagnostics)
            let descriptor = self.responseDescriptor(
              current, displayId: displayId, metadata: metadata.identity)
            completion(.success(descriptor))
          }
        }
      }
    }
  }

  func frame(id: String, displayId: String, index: Int,
             completion reply: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    if operation?.id == id, operation?.stage != nil { reply(.failure(.busy)); return }
    guard let current = operation, current.id == id, !current.lifecycleTerminating,
      let response = current.response, response.displayId == displayId,
      let metadata = response.metadata, !metadata.isClosed, !response.framePending,
      let count = metadata.identity.countForSlot(index), foreground(),
      current.storageOwner.isCurrent else {
      reply(.failure(operation == nil ? .cancelled : .native)); return
    }
    let fence = response.frameFence
    response.framePending = true
    var replied = false
    fetchFrame(response.handle.value, index, metadata.identity, current.storageOwner, fence,
               response.diagnostics) { result in
      precondition(Thread.isMainThread)
      // A platform adapter owns exactly one callback; reject a broken duplicate
      // without publishing its matrix or altering an already settled generation.
      guard !replied else { if case .success(let frame) = result { frame.close() }; return }
      replied = true
      defer {
        response.framePending = false
        if current.lifecycleTerminating, self.operation === current {
          let pending = current.pendingTermination; current.pendingTermination = nil
          let closed = self.terminateNow(current)
          pending?.completion(closed)
        }
      }
      if case .failure(.storage) = result, self.operation === current, current.response === response {
        self.hasCleanupFault = true; current.storageOwner.block()
        response.diagnostics.fail(IOSVaultFailure.storage.diagnosticReason)
        reply(.failure(.storage)); self.terminateCurrent(.storage); return
      }
      guard self.operation === current, current.id == id, current.response === response,
        response.frameFence === fence, fence.isCurrent, !current.lifecycleTerminating,
        response.displayId == displayId, response.metadata === metadata, !metadata.isClosed,
        self.foreground(), current.storageOwner.isCurrent else {
        if case .success(let frame) = result { frame.close() }
        reply(.failure(.cancelled)); return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        reply(.failure(failure))
      case .success(let frame):
        defer { frame.close() }
        guard let modules = frame.typedData() else {
          reply(.failure(.native)); return
        }
        reply(.success([
          "version": 1, "id": id, "displayId": displayId,
          "index": index, "count": count, "size": frame.size, "modules": modules,
        ]))
      }
    }
  }

  func concealResponse(id: String, displayId: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let response = current.response else {
      return .success(["version": 1, "id": id, "status": "absent"])
    }
    guard response.displayId == displayId else { return .failure(.cancelled) }
    response.frameFence.close()
    concealDisplay(displayId)
    response.metadata?.close(); response.metadata = nil; response.displayId = nil
    return .success(["version": 1, "id": id, "status": "hidden"])
  }

  func redisplayResponse(id: String,
                         completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let response = current.response else {
      completion(.failure(.cancelled)); return
    }
    guard current.stage == nil, !response.framePending, response.metadata == nil, foreground(), current.storageOwner.isCurrent,
          let actionDeadline = IOSProtectedAction.deadline(now: now())
    else { completion(.failure(.busy)); return }
    response.frameFence.close()
    let presentation = IOSSigningRoundFrameFence()
    response.frameFence = presentation
    redisplayProtected(response.handle.value, actionDeadline, current.storageOwner, response.diagnostics) { result in
      guard self.operation === current, current.response === response else {
        if case .success(let metadata) = result { metadata.close() }
        return
      }
      guard current.stage == nil, response.frameFence === presentation, presentation.isCurrent else {
        if case .success(let metadata) = result { metadata.close() }
        completion(.failure(.busy)); return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        completion(.failure(failure))
      case .success(let metadata):
        guard metadata.identity == response.metadataIdentity else {
          response.diagnostics.mark("signing-metadata-match")
          response.diagnostics.fail("native", nativeStatus: 0)
          metadata.close(); completion(.failure(.native)); return
        }
        guard let displayId = self.makeAlias() else {
          response.diagnostics.mark("signing-admission")
          response.diagnostics.fail("native", nativeStatus: 0)
          metadata.close(); completion(.failure(.native)); return
        }

        response.metadata = metadata; response.displayId = displayId
        let descriptor = self.responseDescriptor(
          current, displayId: displayId, metadata: metadata.identity)
        completion(.success(descriptor))
      }
    }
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
    guard stage.cancelCompletion == nil else { completion(.failure(.busy)); return }
    if stage.phase == .cancelling {
      // Autonomous camera/refusal cleanup already owns the worker. Join its
      // exact pending receipt rather than reporting absence before it settles.
      stage.cancelCompletion = completion
      return
    }
    if stage.prepared == nil && ![.scanning, .awaitingCameraStop, .awaitingHidden, .preparing].contains(stage.phase) {
      completion(.success(["version": 1, "id": id, "status": "absent", "retained": false])); return
    }
    stage.cancelCompletion = completion
    _ = rollbackStage(current, stage: stage, failure: .cancelled, drainAsynchronously: true)
  }

  func cancelReview(id: String, reviewId: String) -> Result<[String: Any], IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let stage = current.stage,
          stage.phase == .reviewing, stage.reviewId == reviewId,
          let token = stage.requestRetire else {
      let retained = operation.map { $0.id == id && $0.storageOwner.isCurrent && $0.response != nil } ?? false
      return .success(["version": 1, "id": id, "status": "absent", "retained": retained])
    }
    let status = concealRequest(token.value)
    guard [UInt32(0), 2, 5].contains(status) else {
      hasCleanupFault = true; current.storageOwner.block(); return .failure(.storage)
    }
    stage.review?.close(); current.stage = nil
    let retained = false
    closeIfEmpty(current)
    return .success(["version": 1, "id": id, "status": "cancelled", "retained": retained])
  }

  func terminate(id: String,
                 completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id else {
      completion(.success(["version": 1, "id": id, "status": "absent"])); return
    }
    current.abortedScan = nil
    guard current.stage?.cleanupFailed != true else { completion(.failure(.storage)); return }
    if current.response?.framePending == true {
      guard current.pendingTermination == nil else { completion(.failure(.busy)); return }
      current.pendingTermination = (id, completion)
      interrupt()
      return
    }
    if let stage = current.stage, stage.phase == .scanning {
      guard current.pendingTermination == nil else { completion(.failure(.busy)); return }
      current.pendingTermination = (id, completion)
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
      guard current.pendingTermination == nil else { completion(.failure(.busy)); return }
      current.pendingTermination = (id, completion)
      if let stage = current.stage { rollbackPreparedOnExitIfReady(current, stage: stage) }
      return
    }
    completion(terminateNow(current))
  }

  private func terminateNow(_ current: Operation) -> Result<[String: Any], IOSVaultFailure> {
    if operation === current { endKeepAwake(current.id) }
    let id = current.id
    let released: Bool
    if let token = current.terminalCancel {
      released = [UInt32(0), 2, 5].contains(terminalCancel(token.value))
    } else if let scan = current.stage?.scan {
      released = [UInt32(0), 2, 5].contains(cancelIntake(scan.value))
    } else { released = false }
    guard released else {
      hasCleanupFault = true; current.storageOwner.block(); return .failure(.storage)
    }
    close(current)
    return hasCleanupFault ? .failure(.storage) : .success(["version": 1, "id": id, "status": "closed"])
  }

  /// Capture can also retire the credential or unified parent synchronously.
  /// Notify the exact Flutter route before either parent can drop its round.
  func notifyPrivacyRevocation() {
    precondition(Thread.isMainThread)
    guard let current = operation, !current.privacyRevocationSent else { return }
    current.privacyRevocationSent = true
    event(envelope(current, phase: "revoked", result: [:]))
  }

  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current = operation else { return }
    current.abortedScan = nil
    if current.response?.framePending == true {
      current.lifecycleTerminating = true
      if let display = current.response?.displayId { concealDisplay(display) }
      current.response?.frameFence.close(); current.response?.metadata?.close(); current.response?.metadata = nil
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
      return
    }
    let released: Bool
    if let token = current.terminalCancel {
      released = [UInt32(0), 2, 5].contains(terminalCancel(token.value))
    } else if let scan = current.stage?.scan {
      released = [UInt32(0), 2, 5].contains(cancelIntake(scan.value))
    } else { released = false }
    if !released { hasCleanupFault = true; current.storageOwner.block() }
    close(current)
  }

  private func terminateCurrent(_ failure: IOSVaultFailure) {
    guard let current = operation else { return }
    if failure != .cancelled {
      event(envelope(current, phase: "error", result: errorResult(failure)))
    }
    _ = terminateNow(current)
  }

  /// A replacement request is provisional until it produces a reviewed round
  /// or a replay response. Rejecting that stage restores an eligible predecessor;
  /// an expired predecessor is terminally retired instead.
  @discardableResult
  private func rollbackStage(
    _ current: Operation, stage: Stage, failure: IOSVaultFailure,
    drainAsynchronously: Bool = false
  ) -> Bool {
    guard operation === current, current.stage === stage else { return true }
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
    stage.phase = .cancelling
    var retainedOutcome: Bool?
    var terminalExitSettled = false
    if stage.cleanupDeadline == nil { stage.cleanupDeadline = now() + IOSProtectedAction.seconds }
    let cleanupDeadline = stage.cleanupDeadline!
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
      if [UInt32(0), 2].contains(status),
         let handoff = self.preparedHandoff, !terminalExitSettled,
         current.lifecycleTerminating || current.pendingTermination != nil,
         let terminal = stage.prepared?.value.terminal_cancel ?? current.terminalCancel?.value {
        // Either exact terminal may own an unadopted replacement's closing
        // marker. Drain both on the worker before releasing the native owner.
        stage.nativeCallbacks += 1
        handoff.retire(terminal, current.terminalCancel?.value, cleanupDeadline) { status in
          defer { self.finishPreparedCallback(stage) }
          terminalExitSettled = true; retainedOutcome = false
          finish([UInt32(0), 2, 5].contains(status) ? 0 : 9)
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
      if status == 5 {
        self.close(current)
        completion?(.failure(.expired))
        cancelledReply(false)
        return
      }
      guard [UInt32(0), 2].contains(status) else {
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
      if current.lifecycleTerminating {
        _ = self.terminateNow(current)
        completion?(.failure(.cancelled))
        cancelledReply(false)
        return
      }
      if let pending = current.pendingTermination {
        current.pendingTermination = nil
        pending.completion(self.terminateNow(current))
        completion?(.failure(.cancelled))
        cancelledReply(false)
        return
      }
      current.stage = nil
      self.closeIfEmpty(current)
      if let response = current.response, self.operation === current, current.storageOwner.isCurrent {
        current.abortedScan = (requestedId, stage.alias, response)
      }
      completion?(.failure(failure))
      cancelledReply(self.retainedAbortAssociation(current, id: requestedId, alias: stage.alias))
    }
    if let prepared = stage.prepared, let handoff = preparedHandoff {
      handoff.abort(prepared.value.candidate, cleanupDeadline) { result in
        if (current.lifecycleTerminating || current.pendingTermination != nil),
           [UInt32(2), 5, 15].contains(result.status), result.retained == 0 {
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
      drainIntake(stage.scan.value, cleanupDeadline, finish)
      return true
    }
    let status = cancelIntake(stage.scan.value)
    if status == 4 {
      drainIntake(stage.scan.value, cleanupDeadline, finish)
      return true
    }
    finish(status)
    return [UInt32(0), 2, 5].contains(status)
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
    endKeepAwake(current.id)
    current.storageOwner.close()
    pending?.completion(.failure(.cancelled))
  }

  private func responseDescriptor(_ current: Operation, displayId: String, metadata: IOSSigningRoundMetadata.Identity,
                                  outcome: String? = nil) -> [String: Any] {
    var value: [String: Any] = [
      "version": 1, "id": current.id, "phase": "response",
      "displayId": displayId, "frameCount": metadata.frameCount,
      "coarserFrameCounts": metadata.coarserFrameCounts, "repairFrameCount": metadata.repairFrameCount,
    ]
    if let outcome { value["outcome"] = outcome }
    return value
  }

  private func envelope(_ current: Operation, phase: String, result: [String: Any]) -> [String: Any] {
    ["version": 1, "kind": "sharedSpend", "id": current.id, "phase": phase, "result": result]
  }
  private func errorCode(_ failure: IOSVaultFailure) -> String {
    switch failure {
    case .invalidInput: return "invalid_input"
    case .bindingMismatch: return "binding_mismatch"
    case .mixedPurpose: return "mixed_purpose"
    case .signingFailed: return "signing_failed"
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
    case .resourceLimit: return "resource_limit"
    case .unsupportedAddress: return "unsupported_address"
    case .externalSaplingRecipient: return "external_sapling_recipient"
    case .orchardInflow: return "orchard_inflow"
    case .saplingNewFunds: return "sapling_new_funds"
    case .unsupportedRequest: return "unsupported_request"
    case .unsupportedVersion: return "unsupported_version"
    case .roundContinuationUnavailable: return "round_continuation_unavailable"
    case .networkMismatch: return "network_mismatch"
    case .consensusBranchExpiry: return "consensus_branch_expiry"
    case .expiryOutOfRange: return "expiry_out_of_range"
    case .oneTimeAddressVerificationDisabled: return "one_time_address_verification_disabled"
    case .pqTransparentNotOwned: return "pq_transparent_not_owned"
    default: return "native"
    }
  }
  private func errorResult(_ failure: IOSVaultFailure) -> [String: Any] {
    if failure.nativeStatus != nil { return failure.signingErrorResult }
    return ["code": errorCode(failure)]
  }
  private static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }
  private static func zero(_ token: VaultNativeToken) -> Bool { !nonzero(token) }
  private static func same(
    _ lhs: VaultRoundResponseHandle, _ rhs: VaultRoundResponseHandle
  ) -> Bool {
    IOSSharedSpendBytes.sameToken(lhs.display, rhs.display) &&
      IOSSharedSpendBytes.sameToken(lhs.acknowledgement, rhs.acknowledgement)
  }
  static func validResponse(_ response: VaultRoundResponseHandle) -> Bool {
    nonzero(response.display) && nonzero(response.acknowledgement)
  }
}
