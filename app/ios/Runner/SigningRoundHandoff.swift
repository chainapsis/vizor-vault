import Foundation

// Forward transitions from scan adoption through response presentation.
// Cancellation, rollback, and final release remain with the coordinator.
extension IOSSigningRoundCoordinator {
  struct HandoffAccess { fileprivate init() {} }
  private var round: HandoffContext { handoffContext(HandoffAccess()) }

  var hasSigningDisplay: Bool {
    guard !hasCleanupFault, let current = round.operation, current.retained else { return false }
    if let stage = current.stage { return stage.phase == .reviewing && stage.review != nil }
    return current.response?.displayId != nil
  }

  func reportBackgroundDisplay() {
    precondition(Thread.isMainThread)
    if hasSigningDisplay { _ = round.operation?.storageOwner.privateWork?.phase(.signingDisplay) }
  }

  func adopt(id: String, begin: VaultRoundScanResult,
             storageOwner: IOSVaultStorageGate.Owner) -> Result<Adoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let nonzero = Self.nonzero(begin.scan)
    if begin.status == 9 {
      round.markCleanupFault(); storageOwner.block()
      if nonzero { _ = round.cancelIntake(begin.scan) }
      if round.operation == nil { storageOwner.close() } else { round.terminateCurrent(.storage) }
      return .failure(.storage)
    }
    guard begin.status == 0, nonzero, begin.unique_fragments == 0,
          begin.expected_fragments == 0, [UInt32(0), 4].contains(begin.frame_state) else {
      if nonzero { _ = round.cancelIntake(begin.scan) }
      if round.operation == nil { storageOwner.close() }
      return .failure(begin.status == 4 ? .busy : begin.status == 7 ? .unavailable : .native)
    }
    let replacementCandidate = begin.frame_state == 4
    if replacementCandidate && round.operation?.response == nil {
      let released = [UInt32(0), 2, 5].contains(round.cancelIntake(begin.scan))
      if !released {
        round.markCleanupFault()
        round.operation?.storageOwner.block()
      }
      if round.operation == nil { storageOwner.close() }
      return .failure(released ? .native : .storage)
    }
    guard round.foreground(), !hasCleanupFault, canStart(id: id),
          let alias = round.makeAlias(), IOSSharedSpendBytes.isDigest(alias) else {
      let released = [UInt32(0), 2, 5].contains(round.cancelIntake(begin.scan))
      if !released { round.markCleanupFault(); storageOwner.block() }
      if round.operation == nil { storageOwner.close() }
      return .failure(round.operation == nil ? .inactive : .busy)
    }
    let current: Operation
    if let existing = round.operation {
      guard existing.storageOwner === storageOwner else {
        _ = round.cancelIntake(begin.scan); return .failure(.storage)
      }
      current = existing
    } else {
      current = Operation(id: id, storageOwner: storageOwner)
      round.operation = current
    }
    // Retain only the native predecessor for explicit rollback or replay.
    if let response = current.response {
      response.frameFence.close()
      if let displayId = response.displayId { round.concealDisplay(displayId) }
      response.metadata?.close()
      response.metadata = nil
      response.displayId = nil
    }
    current.stage = Stage(
      alias: alias, scan: begin.scan,
      replacementCandidate: replacementCandidate)
    current.stage?.originalId = id
    current.abortedScan = nil
    if storageOwner.privateWork == nil && round.workEffects.bind(VAULT_WORK_SIGNING_ROUND, root: storageOwner,
      protect: { [weak self, weak storageOwner] in
        self?.round.markCleanupFault()
        if let storageOwner { storageOwner.block(); self?.round.retireRoot(storageOwner) }
      },
      retire: { [weak self, weak storageOwner] _ in if let storageOwner { self?.round.retireRoot(storageOwner) } }) == nil {
      _ = round.rollbackStage(current, stage: current.stage!, failure: .busy)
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
      if result.status == 9 { round.markCleanupFault(); storageOwner.block() }
      if nonzero, ![UInt32(0), 2, 5].contains(round.cancelIntake(result.scan)) {
        round.markCleanupFault(); storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : (result.status == 5 ? .expired : .native))
    }

    guard round.operation == nil, !hasCleanupFault, storageOwner.isCurrent,
          storageOwner.privateWork?.kind == VAULT_WORK_UNIFIED_SCAN, storageOwner.privateWork?.live == true,
          IOSSharedSpendBytes.isDigest(alias),
          alias != stopped?.handle else {
      if ![UInt32(0), 2, 5].contains(round.cancelIntake(result.scan)) {
        round.markCleanupFault(); storageOwner.block()
      }
      return .failure(hasCleanupFault ? .storage : .busy)
    }
    let current = Operation(id: id, storageOwner: storageOwner)
    let stage = Stage(
      alias: alias, scan: result.scan,
      replacementCandidate: false)
    stage.originalId = id
    current.stage = stage
    round.operation = current
    let state: String
    if isProgress {
      if let stopped {
        guard stopped.claim(selectedHandle: alias), registerCamera(alias) else {
          _ = round.rollbackStage(current, stage: stage, failure: .native)
          return .failure(hasCleanupFault ? .storage : .native)
        }
      }
      state = "scanning"
    } else {
      guard let stopped else {
        _ = round.rollbackStage(current, stage: stage, failure: .native)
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
    guard round.operation == nil, let alias = round.makeAlias(),
          IOSSharedSpendBytes.isDigest(alias) else { return nil }
    return alias
  }

  func ownsHandle(_ alias: String) -> Bool { round.operation?.stage?.alias == alias }
  func ownsScanCancellation(id: String, handle alias: String) -> Bool {
    guard let current = round.operation, let stage = current.stage else { return false }
    return stage.alias == alias && (stage.originalId ?? current.id) == id
  }
  func id(for alias: String) -> String? { round.operation?.stage?.alias == alias ? round.operation?.id : nil }
  func token(for alias: String) -> VaultNativeToken? { round.operation?.stage?.alias == alias ? round.operation?.stage?.scan.value : nil }
  func storageOwner(for alias: String) -> IOSVaultStorageGate.Owner? {
    guard let current = round.operation, current.stage?.alias == alias,
          current.storageOwner.isCurrent else { return nil }
    return current.storageOwner
  }
  func previewFailed(id: String, handle: String) {
    precondition(Thread.isMainThread)
    guard let current = round.operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase != .authorizing else { return }
    _ = round.rollbackStage(current, stage: stage, failure: .unavailable,
                      drainAsynchronously: stage.phase == .preparing)
  }

  func retainsReview(id: String, reviewId: String, binding: String) -> Bool {
    guard let current = round.operation, current.id == id, current.retained,
          let stage = current.stage, stage.phase == .reviewing else { return false }
    return stage.reviewId == reviewId && stage.review?.bindingHex == binding && stage.reviewToken != nil
  }

  func reviewScanAlias(id: String, reviewId: String) -> String? {
    guard let current = round.operation, current.id == id, let stage = current.stage,
          stage.reviewId == reviewId else { return nil }
    return stage.alias
  }

  func isPresentationReady(id: String, handle: String) -> Bool {
    guard let current = round.operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase == .reviewing, stage.review != nil,
          current.retained else { return false }
    return true
  }

  func allowsCamera(_ alias: String) -> Bool {
    guard let current = round.operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning,
          round.foreground(), current.storageOwner.isCurrent,
          current.storageOwner.privateWork?.live == true else { return false }
    return true
  }

  /// A live scanning stage stays paused across transient inactivity.
  func canPauseCamera(_ alias: String) -> Bool {
    guard !hasCleanupFault, let current = round.operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning, current.retained else { return false }
    return true
  }

  func acceptFrame(_ result: VaultRoundScanResult, handle alias: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = round.operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .scanning else { return nil }
    if result.status == 9 {
      round.markCleanupFault()
      current.storageOwner.block()
      round.terminateCurrent(.storage)
      return nil
    }
    if let failure = IOSVaultFailure.requestRefusal(result.status) {
      let canonical = Self.zero(result.scan) && result.unique_fragments == 0 &&
        result.expected_fragments == 0 && result.frame_state == 0

      round.rollbackStage(current, stage: stage, failure: canonical ? failure : .native)
      return nil
    }
    guard current.retained else {
      round.terminateCurrent(.cancelled); return nil
    }
    if result.status == 5 { round.terminateCurrent(.expired); return nil }
    guard result.status == 0 || result.status == 4 else {
      round.rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard IOSSharedSpendBytes.sameToken(result.scan, stage.scan.value) else {
      round.rollbackStage(current, stage: stage, failure: .native); return nil
    }
    guard (1...UInt32(IOSSigningRoundLimits.requestUniqueFragments)).contains(result.unique_fragments),
          (1...UInt32(IOSSigningRoundLimits.requestSourceParts)).contains(result.expected_fragments) else {
      round.rollbackStage(current, stage: stage, failure: .native); return nil
    }
    let isProgress = result.status == 4 && [UInt32(1), 2].contains(result.frame_state)
    let isReady = result.status == 0 && result.frame_state == 3
    guard isProgress || isReady else {
      round.rollbackStage(current, stage: stage, failure: .native); return nil
    }
    if isProgress {

      let progress: [String: Any] = [
        "uniqueFragments": result.unique_fragments,
        "expectedFragments": result.expected_fragments,
      ]
      round.event(envelope(current, phase: "scanProgress", result: progress))
      return ["ok": true, "handle": alias, "status": "incomplete"]
        .merging(progress) { old, _ in old }
    }
    if isReady {
      stage.finalProgress = .init(unique: result.unique_fragments, expected: result.expected_fragments)
      stage.phase = .awaitingCameraStop
      return ["ok": true, "handle": alias, "status": "sharedSpendAccepted"]
    }
    round.rollbackStage(current, stage: stage, failure: .native)
    return nil
  }

  // The Flutter scanReady payload carries only the handle.
  func readyProgress(id: String, handle: String) -> IOSSelectedScanMailbox.Progress? {
    precondition(Thread.isMainThread)
    guard let current = round.operation, current.id == id, let stage = current.stage,
          stage.alias == handle, stage.phase == .awaitingHidden else { return nil }
    return stage.finalProgress
  }

  func cameraStopped(handle alias: String, result: VaultRoundHiddenResult,
                     completeCamera: () -> Bool, emitEvent: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = round.operation, let stage = current.stage,
          stage.alias == alias, stage.phase == .awaitingCameraStop else { return false }
    guard result.status == 0, Self.nonzero(result.hidden) else {
      if result.status == 9 {
        round.markCleanupFault(); current.storageOwner.block(); round.terminateCurrent(.storage)
      } else if result.status == 5 {
        round.terminateCurrent(.expired)
      }
      else { round.rollbackStage(current, stage: stage, failure: .native) }
      return false
    }
    guard completeCamera(), current.retained else {
      round.terminateCurrent(.cancelled)
      return false
    }
    stage.hidden = IOSNativeHandle(result.hidden)
    stage.phase = .awaitingHidden

    if emitEvent {
      round.event(envelope(current, phase: "scanReady", result: ["handle": alias]))
    }
    return true
  }

  func acknowledgeHidden(id: String, handle alias: String,
                         completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = round.operation, current.id == id, let stage = current.stage,
          stage.alias == alias, stage.phase == .awaitingHidden, let hidden = stage.hidden else {
      completion(.failure(round.operation == nil ? .cancelled : .busy)); return
    }
    guard current.retained else {
      completion(.failure(.cancelled)); round.terminateCurrent(.cancelled); return
    }
    round.endKeepAwake(current.id)
    stage.phase = .preparing
    stage.preparationCompletion = completion
    let receive: (VaultRoundHiddenAcknowledgeResult) -> Void = { result in
      var native = result
      defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
      guard self.round.operation === current, current.stage === stage else { return }
      if stage.phase == .cancelling { return }
      guard stage.phase == .preparing else { return }
      if current.lifecycleTerminating {
        if stage.prepared != nil {
          self.round.rollbackStage(current, stage: stage, failure: .cancelled, drainAsynchronously: true)
          return
        }
        if native.status == 0, [UInt32(1), 3].contains(native.outcome),
           Self.nonzero(native.terminal_cancel) {
          current.terminalCancel = IOSNativeHandle(native.terminal_cancel)
        }
        _ = self.round.terminateNow(current)
        completion(.failure(.cancelled))
        return
      }
      guard native.status == 0 else {
        let failure: IOSVaultFailure
        switch native.status {
        case 5: failure = .expired
        case 9: failure = .storage
        case 11: failure = .rustStatus(native.status)
        case 1, 3, 8, 13, 19, 20, 22, 23, 26, 27, 28, 29, 30, 31, 32, 33, 34:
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
          self.round.markCleanupFault(); current.storageOwner.block()
          completion(.failure(failure)); self.round.terminateCurrent(failure)
        } else if failure == .expired { completion(.failure(failure)); self.round.terminateCurrent(failure) }
        else { self.round.rollbackStage(current, stage: stage, failure: failure) }
        return
      }
      guard native.outcome == 1 && !stage.replacementCandidate ||
        native.outcome == 2 && stage.replacementCandidate && current.response != nil ||
        native.outcome == 3 && stage.replacementCandidate else {
        self.round.rollbackStage(current, stage: stage, failure: .native)
        return
      }
      if native.outcome == 2 {
        guard Self.zero(native.review), Self.zero(native.request_retire), Self.zero(native.terminal_cancel),
              Self.validResponse(native.response),
              let predecessor = current.response,
              Self.same(native.response, predecessor.handle.value) else {
          completion(.failure(.native)); self.round.terminateCurrent(.native); return
        }
        guard let actionDeadline = IOSProtectedAction.deadline(now: self.round.now()) else {
          completion(.failure(.expired)); self.round.terminateCurrent(.expired); return
        }
        stage.nativeCallbacks += 1
        var redisplayPending = true
        self.round.redisplayProtected(
          native.response, actionDeadline, current.storageOwner, predecessor.diagnostics
        ) { result in
          guard redisplayPending else {
            if case .success(let metadata) = result { metadata.close() }
            return
          }
          redisplayPending = false
          defer { self.round.finishPreparedCallback(stage) }
          guard self.round.operation === current, current.stage === stage, stage.phase == .preparing else {
            if case .success(let metadata) = result { metadata.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let metadata) = result { metadata.close() }
            _ = self.round.terminateNow(current)
            completion(.failure(.cancelled))
            return
          }
          switch result {
          case .failure(let failure):
            predecessor.diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.round.terminateCurrent(failure)
          case .success(let metadata):

            if metadata.identity != predecessor.metadataIdentity {
              metadata.close(); completion(.failure(.native)); self.round.terminateCurrent(.native); return
            }
            guard let displayId = self.round.makeAlias() else {
              metadata.close(); completion(.failure(.native)); self.round.terminateCurrent(.native); return
            }
            current.nativeOperationId = metadata.operationId
            if let display = current.response?.displayId { self.round.concealDisplay(display) }
            current.response?.frameFence.close(); current.response?.metadata?.close()
            current.response = Response(
              handle: IOSNativeHandle(predecessor.handle.value), metadata: metadata, displayId: displayId,
              diagnostics: predecessor.diagnostics)
            current.stage = nil
            if let pending = current.pendingTermination {
              current.pendingTermination = nil
              let outcome = self.round.terminateNow(current)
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
        completion(.failure(.native)); self.round.terminateCurrent(.native); return
      }
      stage.reviewToken = IOSNativeHandle(native.review)
      stage.requestRetire = IOSNativeHandle(native.request_retire)
      if stage.prepared == nil { current.terminalCancel = IOSNativeHandle(native.terminal_cancel) }
      stage.phase = stage.prepared == nil ? .reviewing : .preparing
      guard let actionDeadline = IOSProtectedAction.deadline(now: self.round.now()) else {
        completion(.failure(.expired)); self.round.terminateCurrent(.expired); return
      }
      stage.actionDeadline = actionDeadline
      let replacement = native.outcome == 3
      let read: Review = { token, deadline, owner, done in
        if let prepared = stage.prepared, let handoff = self.round.preparedHandoff {
          handoff.review(prepared.value, deadline, owner, done)
        } else { self.round.review(token, deadline, owner, done) }
      }
      let preparedRead = stage.prepared != nil
      var readPending = true
      let receiveReview: (Result<IOSSigningRoundReview, IOSVaultFailure>) -> Void = { result in
        guard readPending else { return }
        readPending = false
        defer { if preparedRead { self.round.finishPreparedCallback(stage) } }
        guard self.round.operation === current, current.stage === stage,
              stage.phase == (stage.prepared == nil ? .reviewing : .preparing) else {
          if case .success(let review) = result { review.close() }
          return
        }
        switch result {
        case .failure(let failure):
          if stage.prepared != nil { self.round.rollbackStage(current, stage: stage, failure: failure) }
          else { completion(.failure(failure)); self.round.terminateCurrent(failure) }
        case .success(let review):

          if stage.prepared != nil {
            self.commitDecodedReview(review, current: current, stage: stage, replacement: replacement)
            return
          }

          guard let reviewId = self.round.makeAlias() else {
            review.close(); completion(.failure(.native)); self.round.terminateCurrent(.native); return
          }
          let priorNativeId = current.nativeOperationId
          guard replacement == (priorNativeId != nil && priorNativeId != review.operationId) else {
            review.close(); completion(.failure(.native)); self.round.terminateCurrent(.native); return
          }
          let ownerId: String
          if replacement {
            guard let replacementId = self.round.makeAlias() else {
              review.close(); completion(.failure(.native)); self.round.terminateCurrent(.native); return
            }
            current.id = replacementId
            ownerId = replacementId
          } else {
            ownerId = current.id
          }
          current.nativeOperationId = review.operationId
          if let display = current.response?.displayId { self.round.concealDisplay(display) }
          current.response?.frameFence.close(); current.response?.metadata?.close()
          current.response = nil
          stage.review = review; stage.reviewId = reviewId
          if let pending = current.pendingTermination {
            current.pendingTermination = nil
            if pending.requestedId != current.id {
              pending.completion(.success(["version": 1, "id": pending.requestedId, "status": "absent"]))
            } else {
              let outcome = self.round.terminateNow(current)
              pending.completion(outcome)
              completion(.failure(.cancelled))
              return
            }
          }
          if current.lifecycleTerminating {
            _ = self.round.terminateNow(current); completion(.failure(.cancelled)); return
          }

          completion(.success([
            "version": 1, "outcome": replacement ? "replaced" : "reviewed",
            "id": id, "ownerId": ownerId,
            "phase": "reviewing", "reviewId": reviewId,
            "binding": review.bindingHex, "review": review.review,
          ]))
        }
      }
      func startRead() {
        guard current.retained, let token = stage.reviewToken else {
          self.round.rollbackStage(current, stage: stage, failure: .cancelled); return
        }
        guard self.round.now() < actionDeadline else {
          self.round.rollbackStage(current, stage: stage, failure: .expired); return
        }
        if preparedRead { stage.nativeCallbacks += 1 }
        read(token.value, actionDeadline, current.storageOwner, receiveReview)
      }
      if stage.prepared != nil && !self.round.foreground() {
        stage.resumePreparation = startRead
      } else { startRead() }
    }
    if let handoff = round.preparedHandoff {
      stage.originalId = id
      stage.nativeCallbacks += 1
      var preparePending = true
      handoff.prepare(hidden.value) { result in
        guard preparePending else { return }
        preparePending = false
        defer { self.round.finishPreparedCallback(stage) }
        var prepared = result
        defer { withUnsafeMutableBytes(of: &prepared) { IOSSharedSpendBytes.erase($0) } }
        guard self.round.operation === current, current.stage === stage, stage.phase == .preparing else {
          if prepared.status == 0, Self.nonzero(prepared.candidate) {
            stage.nativeCallbacks += 1
            if stage.cleanupDeadline == nil { stage.cleanupDeadline = self.round.now() + IOSProtectedAction.seconds }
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
                self.round.markCleanupFault()
                current.storageOwner.block()
              }
              self.round.finishPreparedCallback(stage)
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
            self.round.rollbackStage(current, stage: stage, failure: .native); return
          }
          stage.prepared = IOSNativeHandle(prepared)
          guard Self.nonzero(prepared.request_retire), Self.nonzero(prepared.terminal_cancel),
                Self.zero(prepared.response.display), Self.zero(prepared.response.acknowledgement),
                prepared.review_bytes > 0,
                Int(prepared.review_bytes) <= IOSSigningRoundLimits.maximumReviewBytes else {
            self.round.rollbackStage(current, stage: stage, failure: .native); return
          }
        } else {
          guard withUnsafeBytes(of: prepared.review_binding, { $0.allSatisfy { $0 == 0 } }),
                prepared.review_bytes == 0 else {
            self.round.rollbackStage(current, stage: stage, failure: .native); return
          }
        }
        receive(mapped)
      }
    } else { round.acknowledge(hidden.value, receive) }
  }

  private func commitDecodedReview(
    _ review: IOSSigningRoundReview, current: Operation, stage: Stage, replacement: Bool
  ) {
    guard let prepared = stage.prepared, let handoff = round.preparedHandoff else {
      review.close(); return
    }
    let candidate = prepared.value
    let binding = withUnsafeBytes(of: candidate.review_binding) { Array($0) }
    guard let deadline = stage.actionDeadline, round.now() < deadline else {
      review.close(); round.rollbackStage(current, stage: stage, failure: .expired); return
    }
    guard review.binding == binding, current.retained else {
      review.close(); round.rollbackStage(current, stage: stage, failure: .cancelled); return
    }
    if !round.foreground() {
      stage.review = review
      stage.resumePreparation = {
        stage.review = nil
        self.commitDecodedReview(review, current: current, stage: stage, replacement: replacement)
      }
      return
    }
    guard review.pinSigningDetail != nil else {
      review.close(); round.rollbackStage(current, stage: stage, failure: .native); return
    }
    guard let reviewId = round.makeAlias(), IOSSharedSpendBytes.isDigest(reviewId),
          replacement == (current.nativeOperationId != nil && current.nativeOperationId != review.operationId) else {
      review.close(); round.rollbackStage(current, stage: stage, failure: .native); return
    }
    let ownerId: String
    if replacement {
      guard let alias = round.makeAlias(), IOSSharedSpendBytes.isDigest(alias), alias != current.id else {
        review.close(); round.rollbackStage(current, stage: stage, failure: .native); return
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
      guard self.round.operation === current, current.stage === stage, stage.phase == .committing else { return }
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
        if failure == .storage { self.round.markCleanupFault(); current.storageOwner.block() }
        self.round.rollbackStage(current, stage: stage, failure: failure)
        return
      }
      if valid(receipt) {
        stage.committed = true
        guard self.round.now() < deadline else {
          self.round.rollbackStage(current, stage: stage, failure: .expired); return
        }
        guard current.retained else {
          self.round.rollbackStage(current, stage: stage, failure: .cancelled); return
        }
        if !self.round.foreground() {
          let held = IOSNativeHandle(receipt)
          stage.resumePreparation = { defer { held.close() }; resolve(held.value, queried: queried) }
          return
        }
        stage.reviewToken?.close(); stage.requestRetire?.close()
        stage.reviewToken = IOSNativeHandle(receipt.review)
        stage.requestRetire = IOSNativeHandle(receipt.request_retire)
        current.terminalCancel = IOSNativeHandle(receipt.terminal_cancel)
        current.id = ownerId; current.nativeOperationId = review.operationId
        if let display = current.response?.displayId { self.round.concealDisplay(display) }
        current.response?.frameFence.close(); current.response?.metadata?.close()
        current.response = nil
        stage.phase = .reviewing
        let completion = stage.preparationCompletion
        stage.preparationCompletion = nil
        completion?(.success(reply))
      } else if !queried {
        // A malformed/lost result does not establish whether commit happened.
        // Query the exact candidate once; never resubmit commit.
        if stage.cleanupDeadline == nil { stage.cleanupDeadline = self.round.now() + IOSProtectedAction.seconds }
        stage.nativeCallbacks += 1
        var statePending = true
        handoff.state(candidate.candidate, stage.cleanupDeadline!) {
          guard statePending else { return }; statePending = false
          defer { self.round.finishPreparedCallback(stage) }
          resolve($0, queried: true)
        }
      } else if receipt.status == 0, [UInt32(1), 3, 4].contains(receipt.state),
                Self.zero(receipt.review), Self.zero(receipt.request_retire), Self.zero(receipt.terminal_cancel) {
        self.round.rollbackStage(current, stage: stage, failure: .native)
      } else if current.lifecycleTerminating || current.pendingTermination != nil {
        self.round.rollbackStage(current, stage: stage, failure: .cancelled)
      } else {
        // Unknown cleanup cannot admit another owner or offer an old response.
        self.round.markCleanupFault(); current.storageOwner.block()
        let completion = stage.preparationCompletion
        stage.preparationCompletion = nil
        completion?(.failure(.storage))
      }
    }
    func submit() {
      guard self.round.operation === current, current.stage === stage, stage.phase == .committing else { return }
      guard current.retained, self.round.now() < deadline else {
        self.round.rollbackStage(current, stage: stage, failure: current.retained ? .expired : .cancelled)
        return
      }
      if !self.round.foreground() { stage.resumePreparation = submit; return }
      stage.nativeCallbacks += 1
      var commitPending = true
      handoff.commit(candidate.candidate, binding, deadline, current.storageOwner) { receipt in
        guard commitPending else { return }; commitPending = false
        defer { self.round.finishPreparedCallback(stage) }
        if let receipt { resolve(receipt, queried: false) }
        else { submit() }
      }
    }
    submit()
  }

  func finish(id: String, reviewId: String, binding: String,
              admitted: @escaping () -> Void = {},
              refused: @escaping () -> Void = {},
              completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = round.operation, current.id == id, let stage = current.stage,
          stage.phase == .reviewing, stage.reviewId == reviewId,
          let review = stage.review, review.bindingHex == binding,
          let reviewToken = stage.reviewToken else {
      completion(.failure(round.operation == nil ? .cancelled : .native)); return
    }
    guard current.retained else {
      completion(.failure(.storage)); round.terminateCurrent(.cancelled); return
    }
    guard round.foreground() else { completion(.failure(.inactive)); return }
    let diagnostics = IOSPhraseDiagnosticTrace(signing: true)
    stage.diagnostics = diagnostics
    // Matching approval arguments acknowledge delivery. The camera's original
    // scan alias no longer has authority over this review or later signing work.
    stage.prepared?.close(); stage.prepared = nil
    stage.originalId = nil; stage.replacementId = nil
    var protectedAdmitted = false
    round.finishProtected(reviewToken.value, review.binding, review.pinSigningDetail, current.storageOwner, diagnostics, {
      guard self.round.operation === current, current.stage === stage, stage.phase == .reviewing,
            !protectedAdmitted else { return }
      protectedAdmitted = true
      stage.phase = .authorizing
      admitted()
    }) { result in
      guard self.round.operation === current, current.stage === stage,
            stage.phase == (protectedAdmitted ? .authorizing : .reviewing) else { return }
      // Select the legacy terminal reply without granting a protected read.
      if !protectedAdmitted, case .failure = result { refused() }
      if current.lifecycleTerminating {
        _ = self.round.terminateNow(current); completion(.failure(.cancelled)); return
      }
      if !protectedAdmitted {
        if case .approvalLeaseExpired = result {
          diagnostics.fail("expired")
          completion(.failure(.expired)); return
        }
        if case .success = result {
          completion(.failure(.native)); self.round.terminateCurrent(.native); return
        }
      }
      switch result {
      case .approvalLeaseExpired:
        completion(.failure(.native)); self.round.terminateCurrent(.native)
      case .failure(let failure):
        diagnostics.fail(failure.diagnosticReason)
        if failure == .cancelled || (protectedAdmitted && failure == .expired) {
          guard current.retained else {
            let terminalFailure: IOSVaultFailure = current.storageOwner.isCurrent ? .cancelled : .storage
            completion(.failure(terminalFailure)); self.round.terminateCurrent(terminalFailure)
            return
          }
          stage.phase = .reviewing
          completion(.failure(failure))
        } else {
          completion(.failure(failure)); self.round.terminateCurrent(failure)
        }
      case .success(let response):
        let responseOwner = IOSNativeHandle(response)
        guard let redisplayDeadline = IOSProtectedAction.deadline(now: self.round.now()) else {
          diagnostics.mark("signing-lifetime")
          diagnostics.fail("expired", nativeStatus: 0)
          completion(.failure(.expired)); self.round.terminateCurrent(.expired); return
        }
        self.round.redisplayProtected(response, redisplayDeadline, current.storageOwner, diagnostics) { displayed in
          guard self.round.operation === current, current.stage === stage else {
            if case .success(let frames) = displayed { frames.close() }
            return
          }
          if current.lifecycleTerminating {
            if case .success(let metadata) = displayed { metadata.close() }
            _ = self.round.terminateNow(current); completion(.failure(.cancelled)); return
          }
          switch displayed {
          case .failure(let failure):
            diagnostics.fail(failure.diagnosticReason)
            completion(.failure(failure)); self.round.terminateCurrent(failure)
          case .success(let metadata):

            guard metadata.matches(review) else {
              diagnostics.mark("signing-metadata-match")
              diagnostics.fail("native", nativeStatus: 0)
              #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
              IOSAppE2E.recordSigningRoundCoordinatorReject("operationMismatch")
              #endif
              metadata.close(); completion(.failure(.native)); self.round.terminateCurrent(.native); return
            }
            guard let displayId = self.round.makeAlias() else {
              diagnostics.mark("signing-admission")
              diagnostics.fail("native", nativeStatus: 0)
              metadata.close(); completion(.failure(.native)); self.round.terminateCurrent(.native); return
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
    if round.operation?.id == id, round.operation?.stage != nil { reply(.failure(.busy)); return }
    guard let current = round.operation, current.id == id, !current.lifecycleTerminating,
      let response = current.response, response.displayId == displayId,
      let metadata = response.metadata, !metadata.isClosed, !response.framePending,
      let count = metadata.identity.countForSlot(index), current.retained else {
      reply(.failure(round.operation == nil ? .cancelled : .native)); return
    }
    guard round.foreground() else { reply(.failure(.inactive)); return }
    let fence = response.frameFence
    response.framePending = true
    var replied = false
    round.fetchFrame(response.handle.value, index, metadata.identity, current.storageOwner, fence,
               response.diagnostics) { result in
      precondition(Thread.isMainThread)
      // A platform adapter owns exactly one callback; reject a broken duplicate
      // without publishing its matrix or altering an already settled generation.
      guard !replied else { if case .success(let frame) = result { frame.close() }; return }
      replied = true
      defer {
        response.framePending = false
        if current.lifecycleTerminating, self.round.operation === current {
          let pending = current.pendingTermination; current.pendingTermination = nil
          let closed = self.round.terminateNow(current)
          pending?.completion(closed)
        }
      }
      if case .failure(.storage) = result, self.round.operation === current, current.response === response {
        self.round.markCleanupFault(); current.storageOwner.block()
        response.diagnostics.fail(IOSVaultFailure.storage.diagnosticReason)
        reply(.failure(.storage)); self.round.terminateCurrent(.storage); return
      }
      guard self.round.operation === current, current.id == id, current.response === response,
        response.frameFence === fence, fence.isCurrent, !current.lifecycleTerminating,
        response.displayId == displayId, response.metadata === metadata, !metadata.isClosed,
        current.retained else {
        if case .success(let frame) = result { frame.close() }
        reply(.failure(.cancelled)); return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        reply(.failure(failure))
      case .success(let frame):
        defer { frame.close() }
        guard self.round.foreground() else { reply(.failure(.inactive)); return }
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
    guard let current = round.operation, current.id == id, let response = current.response else {
      return .success(["version": 1, "id": id, "status": "absent"])
    }
    guard response.displayId == displayId else { return .failure(.cancelled) }
    response.frameFence.close()
    round.concealDisplay(displayId)
    response.metadata?.close(); response.metadata = nil; response.displayId = nil
    return .success(["version": 1, "id": id, "status": "hidden"])
  }

  func redisplayResponse(id: String,
                         completion: @escaping (Result<[String: Any], IOSVaultFailure>) -> Void) {
    precondition(Thread.isMainThread)
    guard let current = round.operation, current.id == id, let response = current.response else {
      completion(.failure(.cancelled)); return
    }
    guard current.stage == nil, !response.framePending, response.metadata == nil, current.retained,
          let actionDeadline = IOSProtectedAction.deadline(now: round.now())
    else { completion(.failure(.busy)); return }
    guard round.foreground() else { completion(.failure(.inactive)); return }
    response.frameFence.close()
    let presentation = IOSSigningRoundFrameFence()
    response.frameFence = presentation
    round.redisplayProtected(response.handle.value, actionDeadline, current.storageOwner, response.diagnostics) { result in
      guard self.round.operation === current, current.response === response else {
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
        guard let displayId = self.round.makeAlias() else {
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

  private static func zero(_ token: VaultNativeToken) -> Bool { !nonzero(token) }
  private static func same(
    _ lhs: VaultRoundResponseHandle, _ rhs: VaultRoundResponseHandle
  ) -> Bool {
    IOSSharedSpendBytes.sameToken(lhs.display, rhs.display) &&
      IOSSharedSpendBytes.sameToken(lhs.acknowledgement, rhs.acknowledgement)
  }
}
