import Foundation

// Forward steps from scan adoption through response presentation. Every step
// checks that its exact scan, review or response still belongs to the round.
extension IOSSigningRoundCoordinator {
  // MARK: - Scan

  /// The Rust round scan registers its camera slot by live signing-round work
  /// ticket at begin, so native binds that root work before requesting begin.
  @discardableResult
  func bindRoundWorkIfNeeded(storageOwner: IOSVaultStorageGate.Owner) -> Bool {
    guard storageOwner.privateWork == nil else { return true }
    return workEffects.bind(VAULT_WORK_SIGNING_ROUND, root: storageOwner,
      protect: { [weak self, weak storageOwner] in
        self?.hasCleanupFault = true
        if let storageOwner { storageOwner.block(); self?.retireRoot(storageOwner) }
      },
      retire: { [weak self, weak storageOwner] _ in
        if let storageOwner { self?.retireRoot(storageOwner) }
      }) != nil
  }

  func adopt(id: String, begin: VaultRoundScanResult,
             storageOwner: IOSVaultStorageGate.Owner) -> Result<Adoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    let scanned = Self.nonzero(begin.scan)
    func refuse(_ failure: IOSVaultFailure) -> Result<Adoption, IOSVaultFailure> {
      if failure == .storage { hasCleanupFault = true; storageOwner.block() }
      guard scanned else {
        if operation == nil { storageOwner.close() }
        return .failure(failure)
      }
      native.request(VAULT_LIFECYCLE_ROUND_CANCEL, 0) { [self] reply in
        if reply == VAULT_LIFECYCLE_REPLY_STORAGE { hasCleanupFault = true; storageOwner.block() }
        if operation == nil { storageOwner.close() }
      }
      return .failure(failure)
    }
    guard begin.status == 0 else {
      return refuse(scanned ? .storage : VaultNativeStatusTable.roundBeginFailure(begin.status))
    }
    guard scanned, [UInt32(0), 4].contains(begin.frame_state) else { return refuse(.storage) }
    let replacementCandidate = begin.frame_state == 4
    guard native.foreground(), !hasCleanupFault, replacementCandidate == (operation != nil),
          operation.map({ $0.id == id && $0.storageOwner === storageOwner && $0.scan == nil }) ?? true,
          let alias = native.makeAlias() else { return refuse(operation == nil ? .inactive : .busy) }
    let current = operation ?? Operation(id: id, storageOwner: storageOwner)
    operation = current
    // Retain only the native predecessor for rollback or replay.
    hide(current.response)
    current.aborted = nil
    current.scan = Scan(id: id, alias: alias, token: begin.scan, replacementCandidate: replacementCandidate)
    if !bindRoundWorkIfNeeded(storageOwner: storageOwner) {
      cancelHandle(id: id, handle: alias)
      return .failure(hasCleanupFault ? .storage : .busy)
    }
    return .success(Adoption(handle: alias, replacementCandidate: replacementCandidate))
  }

  func adoptUnified(
    id: String, result: VaultRoundScanResult, storageOwner: IOSVaultStorageGate.Owner,
    selectedHandle alias: String
  ) -> Result<UnifiedAdoption, IOSVaultFailure> {
    precondition(Thread.isMainThread)
    guard Self.nonzero(result.scan), Self.progress(result) != nil, operation == nil, !hasCleanupFault,
          storageOwner.isCurrent, storageOwner.privateWork?.kind == VAULT_WORK_UNIFIED_SCAN,
          storageOwner.privateWork?.live == true, IOSSharedSpendBytes.isDigest(alias) else {
      // A failed adoption cannot leave a scan that no alias names.
      hasCleanupFault = true; storageOwner.block()
      native.request(VAULT_LIFECYCLE_ROUND_CANCEL, 0) { _ in }
      return .failure(.storage)
    }
    let current = Operation(id: id, storageOwner: storageOwner)
    current.scan = Scan(id: id, alias: alias, token: result.scan, replacementCandidate: false)
    operation = current
    let ready = result.status == 0
    return .success(UnifiedAdoption(
      session: ["version": 1, "id": id, "handle": alias, "phase": "scanning",
                "signingRound": true, "replacementCandidate": false],
      requestState: ready ? "scanReady" : "scanning"))
  }

  func prepareUnifiedHandle() -> String? {
    precondition(Thread.isMainThread)
    return operation == nil ? native.makeAlias() : nil
  }
  private func scan(_ alias: String) -> Scan? {
    guard let scan = operation?.scan, scan.alias == alias, operation?.review == nil else { return nil }
    return scan
  }
  func ownsHandle(_ alias: String) -> Bool { scan(alias) != nil }
  func id(for alias: String) -> String? { scan(alias)?.id }
  func token(for alias: String) -> VaultNativeToken? { scan(alias)?.token.value }
  func storageOwner(for alias: String) -> IOSVaultStorageGate.Owner? {
    guard scan(alias) != nil, let root = operation?.storageOwner, root.isCurrent else { return nil }
    return root
  }
  func workTicket(forHandle alias: String) -> UInt64? {
    guard scan(alias) != nil else { return nil }
    return operation?.storageOwner.privateWork?.ticket
  }
  func previewFailed(id: String, handle: String) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, current.scan?.alias == handle,
          native.phase() != VAULT_ROUND_PHASE_APPROVAL else { return }
    fail(current, .unavailable)
  }
  func retainsReview(id: String, reviewId: String, binding: String) -> Bool {
    guard let current = operation, current.id == id, retained(current), let review = current.review else { return false }
    return review.id == reviewId && review.value.bindingHex == binding &&
      native.phase() == VAULT_ROUND_PHASE_REVIEW
  }
  func reviewScanAlias(id: String, reviewId: String) -> String? {
    operation?.id == id && operation?.review?.id == reviewId ? operation?.scan?.alias : nil
  }
  func isPresentationReady(id: String, handle: String) -> Bool {
    guard let current = operation, current.id == id, current.scan?.alias == handle else { return false }
    return current.review != nil && native.phase() == VAULT_ROUND_PHASE_REVIEW && retained(current)
  }
  func allowsCamera(_ alias: String) -> Bool {
    canPauseCamera(alias) && native.foreground() && operation?.storageOwner.privateWork?.live == true
  }
  /// A live scan stays paused across transient inactivity.
  func canPauseCamera(_ alias: String) -> Bool {
    guard !hasCleanupFault, let current = operation, scan(alias) != nil else { return false }
    return native.phase() == VAULT_ROUND_PHASE_SCANNING && retained(current)
  }

  private static func progress(_ result: VaultRoundScanResult) -> IOSSelectedScanProgress? {
    let incomplete = result.status == VaultStatusCode.pending && [UInt32(1), 2].contains(result.frame_state)
    guard incomplete || result.status == 0 && result.frame_state == 3 else { return nil }
    return .init(unique: result.unique_fragments, expected: result.expected_fragments)
  }

  /// Rust already moved on, so its final frame is accepted while it stops.
  func acceptCameraFrame(_ result: VaultCameraFrameResult, handle alias: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, let scan = scan(alias), retained(current) else { return nil }
    switch result.outcome {
    case VAULT_CAMERA_FRAME_TERMINAL:
      if result.expected_fragments > 0, result.unique_fragments <= result.expected_fragments {
        scan.progress = IOSSelectedScanProgress(
          unique: result.unique_fragments,
          expected: result.expected_fragments)
      }
      return ["ok": true, "handle": alias, "status": "sharedSpendAccepted"]
    case VAULT_CAMERA_FRAME_PROGRESS:
      let value: [String: Any] = [
        "uniqueFragments": result.unique_fragments, "expectedFragments": result.expected_fragments,
      ]
      if result.expected_fragments > 0, result.unique_fragments <= result.expected_fragments {
        scan.progress = IOSSelectedScanProgress(
          unique: result.unique_fragments,
          expected: result.expected_fragments)
      }
      native.event(envelope(current, phase: "scanProgress", result: value))
      return ["ok": true, "handle": alias, "status": "incomplete"].merging(value) { old, _ in old }
    case VAULT_CAMERA_FRAME_ERROR:
      fail(current, result.error_status == VaultStatusCode.internalError ? .storage :
        IOSVaultFailure.requestRefusal(result.error_status) ??
          (result.error_status == VaultStatusCode.expired ? .expired : .native))
      return nil
    default:
      return nil
    }
  }

  func acceptFrame(_ result: VaultRoundScanResult, handle alias: String) -> [String: Any]? {
    precondition(Thread.isMainThread)
    guard let current = operation, let scan = scan(alias), retained(current) else { return nil }
    guard let progress = Self.progress(result),
          IOSSharedSpendBytes.sameToken(result.scan, scan.token.value) else {
      fail(current, result.status == VaultStatusCode.internalError ? .storage :
        IOSVaultFailure.requestRefusal(result.status) ??
          (result.status == VaultStatusCode.expired ? .expired : .native))
      return nil
    }
    if result.status == 0 {
      scan.progress = progress
      return ["ok": true, "handle": alias, "status": "sharedSpendAccepted"]
    }
    let value: [String: Any] = [
      "uniqueFragments": result.unique_fragments, "expectedFragments": result.expected_fragments,
    ]
    native.event(envelope(current, phase: "scanProgress", result: value))
    return ["ok": true, "handle": alias, "status": "incomplete"].merging(value) { old, _ in old }
  }

  // The Flutter scanReady payload carries only the handle.
  func readyProgress(id: String, handle: String) -> IOSSelectedScanProgress? {
    precondition(Thread.isMainThread)
    return operation?.id == id ? scan(handle)?.progress : nil
  }

  /// Checks the exact Rust round scanner is awaiting the hidden receipt after
  /// camera event 64 already moved it out of AwaitingCameraStop.
  func cameraStopped(handle alias: String, emitEvent: Bool = true) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, let scan = scan(alias), !hasCleanupFault else { return false }
    var token = scan.token.value
    defer { withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    guard native.hasRoundScanAwaitingHidden(token) else { return false }
    if emitEvent { native.event(envelope(current, phase: "scanReady", result: ["handle": alias])) }
    return true
  }

  /// Native reports CAMERA_CAPTURE_CLOSED for the exact camera id. Rust already
  /// moved the bound round scanner AwaitingCameraStop -> AwaitingHidden in the
  /// same call, so the native scanReady publication follows once here.
  func cameraCaptureClosed(ownerTicket: UInt64) -> Bool {
    precondition(Thread.isMainThread)
    guard let current = operation, let scan = current.scan,
          current.storageOwner.privateWork?.ticket == ownerTicket else { return false }
    return cameraStopped(handle: scan.alias)
  }

  // MARK: - Review

  func acknowledgeHidden(id: String, handle alias: String, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let scan = scan(alias), scan.completion == nil,
          native.phase() == VAULT_ROUND_PHASE_STOPPED else {
      completion(.failure(operation == nil ? .cancelled : .busy)); return
    }
    scan.completion = completion
    guard retained(current) else { fail(current, .cancelled, whole: true); return }
    if let ticket = current.storageOwner.privateWork?.ticket { native.reportCameraHidden(ticket) }
    native.endKeepAwake(current.id)
    native.prepare(scan.token.value) { [self] result in
      let prepared = IOSNativeHandle(result)
      guard preparing(current, scan) else { return }
      guard result.status == 0 else {
        fail(current, VaultNativeStatusTable.roundHiddenFailure(result.status)); return
      }
      if result.outcome == 2 { replay(current, scan, result.response); return }
      guard [UInt32(1), 3].contains(result.outcome), (result.outcome == 3) == scan.replacementCandidate,
            Self.nonzero(result.candidate),
            let deadline = IOSProtectedAction.deadline(now: IOSMonotonicClock.now()) else {
        fail(current, .native); return
      }
      whenForeground(current, scan) { [self] in
        native.review(prepared.value, deadline, current.storageOwner) { [self] read in
          guard preparing(current, scan) else { (try? read.get())?.close(); return }
          switch read {
          case .failure(let failure): fail(current, failure)
          case .success(let review):
            guard review.binding == withUnsafeBytes(of: prepared.value.review_binding, { Array($0) }) else {
              review.close(); fail(current, .native); return
            }
            commit(current, scan, prepared, review)
          }
        }
      }
    }
  }

  /// A close that overtook this step answers the caller itself. Rust can
  /// already be idle while the terminal reply is still queued for main.
  private func preparing(_ current: Operation, _ scan: Scan) -> Bool {
    operation === current && current.scan === scan && scan.completion != nil && !hasCleanupFault &&
      !current.ending && native.phase() != VAULT_ROUND_PHASE_CLOSING
  }

  private func whenForeground(_ current: Operation, _ scan: Scan, _ body: @escaping () -> Void) {
    guard preparing(current, scan) else { return }
    guard retained(current) else { fail(current, .cancelled, whole: true); return }
    if native.foreground() { body() } else { scan.resume = { [self] in whenForeground(current, scan, body) } }
  }

  private func commit(_ current: Operation, _ scan: Scan, _ prepared: IOSNativeHandle<VaultRoundPreparedResult>,
                      _ value: IOSSigningRoundReview) {
    let replacement = prepared.value.outcome == 3
    guard replacement == (current.nativeOperationId != nil && current.nativeOperationId != value.operationId),
          let reviewId = native.makeAlias(), let ownerId = replacement ? native.makeAlias() : current.id else {
      value.close(); fail(current, .native); return
    }
    whenForeground(current, scan) { [self] in
      native.commit(prepared.value.candidate, value.binding) { [self] receipt in
        guard preparing(current, scan) else { value.close(); return }
        guard let receipt else { commit(current, scan, prepared, value); return }
        guard receipt.status == 0, receipt.state == 2, Self.nonzero(receipt.review) else {
          value.close()
          fail(current, receipt.status == 0 ? .native : VaultNativeStatusTable.roundCommitFailure(receipt.status))
          return
        }
        let review = Review(id: reviewId, token: receipt.review, value: value)
        whenForeground(current, scan) { [self] in
          hide(current.response)
          current.response = nil
          current.id = ownerId; current.nativeOperationId = value.operationId
          current.review = review
          let completion = scan.completion
          scan.completion = nil
          completion?(.success([
            "version": 1, "outcome": replacement ? "replaced" : "reviewed",
            "id": scan.id, "ownerId": ownerId, "phase": "reviewing", "reviewId": reviewId,
            "binding": value.bindingHex, "review": value.review,
          ]))
        }
      }
    }
  }

  // MARK: - Response

  private func replay(_ current: Operation, _ scan: Scan, _ handle: VaultRoundResponseHandle) {
    guard let held = current.response, scan.replacementCandidate, Self.same(handle, held.handle.value) else {
      fail(current, .native, whole: true); return
    }
    native.redisplay(handle, current.storageOwner, held.diagnostics) { [self] result in
      guard preparing(current, scan) else { (try? result.get())?.close(); return }
      switch present(result, on: held) {
      case .failure(let failure): fail(current, failure, whole: true)
      case .success(let displayId):
        current.scan = nil
        var value = descriptor(current, held, displayId)
        value["outcome"] = "replay"; value["id"] = scan.id; value["ownerId"] = current.id
        scan.completion?(.success(value))
      }
    }
  }

  /// Shows metadata that still describes the same signed response.
  private func present(_ result: Result<IOSSigningRoundMetadata, IOSVaultFailure>,
                       on response: Response) -> Result<String, IOSVaultFailure> {
    switch result {
    case .failure(let failure):
      response.diagnostics.fail(failure.diagnosticReason)
      return .failure(failure)
    case .success(let metadata):
      guard metadata.identity == response.identity, let displayId = native.makeAlias() else {
        response.diagnostics.mark("signing-metadata-match")
        response.diagnostics.fail("native", nativeStatus: 0)
        metadata.close(); return .failure(.native)
      }
      hide(response)
      response.fence = IOSSigningRoundFrameFence()
      response.metadata = metadata; response.displayId = displayId
      return .success(displayId)
    }
  }

  func finish(id: String, reviewId: String, binding: String,
              admitted: @escaping () -> Void = {}, refused: @escaping () -> Void = {},
              completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let review = current.review, review.id == reviewId,
          review.value.bindingHex == binding, native.phase() == VAULT_ROUND_PHASE_REVIEW else {
      completion(.failure(operation == nil ? .cancelled : .native)); return
    }
    guard retained(current) else { fail(current, .cancelled, whole: true); completion(.failure(.storage)); return }
    guard native.foreground() else { completion(.failure(.inactive)); return }
    let diagnostics = IOSPhraseDiagnosticTrace(signing: true)
    review.diagnostics = diagnostics
    // Matching approval arguments acknowledge delivery. The scan alias has no
    // authority over this review or later signing work.
    current.scan = nil
    var started = false
    native.finish(review.token.value, review.value.binding, current.storageOwner, diagnostics, {
      started = true
      admitted()
    }) { [self] result in
      if !started, result.refusal != nil { refused() }
      if let failure = result.refusal { diagnostics.fail(failure.diagnosticReason) }
      // Closing the prompt or its expiry may keep the review. Rust decides.
      let keeps = started && [.cancelled, .expired].contains(result.refusal) &&
        operation === current && retained(current)
      native.request(VAULT_LIFECYCLE_ROUND_SETTLED, keeps ? 1 : 0) { [self] reply in
        guard operation === current else { completion(.failure(result.refusal ?? .cancelled)); return }
        if reply == VAULT_LIFECYCLE_REPLY_ROUND_RESPONSE, case .success(let handle) = result {
          show(handle, review, current, diagnostics, completion); return
        }
        if reply != VAULT_LIFECYCLE_REPLY_ROUND_REVIEW {
          // Rust ended or refused the round. Drop what the app still holds.
          fail(current, result.refusal ?? .native, whole: true)
        }
        completion(.failure(result.refusal ?? .native))
      }
    }
  }

  private func show(_ handle: VaultRoundResponseHandle, _ review: Review, _ current: Operation,
                    _ diagnostics: IOSPhraseDiagnosticTrace, _ completion: @escaping Completion) {
    let owned = IOSNativeHandle(handle)
    native.redisplay(handle, current.storageOwner, diagnostics) { [self] result in
      guard operation === current, native.phase() == VAULT_ROUND_PHASE_RESPONSE, retained(current) else {
        (try? result.get())?.close(); completion(.failure(.cancelled)); return
      }
      guard case .success(let metadata) = result, metadata.matches(review.value),
            let displayId = native.makeAlias() else {
        (try? result.get())?.close()
        diagnostics.mark("signing-metadata-match")
        diagnostics.fail((result.refusal ?? .native).diagnosticReason, nativeStatus: 0)
        fail(current, result.refusal ?? .native, whole: true)
        completion(.failure(result.refusal ?? .native)); return
      }
      current.review = nil
      let response = Response(owned.value, metadata, displayId, diagnostics)
      current.response = response
      completion(.success(descriptor(current, response, displayId)))
    }
  }

  func frame(id: String, displayId: String, index: Int, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    if operation?.id == id, operation?.scan != nil { completion(.failure(.busy)); return }
    guard let current = operation, current.id == id, let response = current.response,
          response.displayId == displayId, response.metadata != nil, !response.framePending,
          retained(current) else {
      completion(.failure(operation == nil ? .cancelled : .native)); return
    }
    guard native.foreground() else { completion(.failure(.inactive)); return }
    let fence = response.fence
    response.framePending = true
    native.frame(response.handle.value, index, current.storageOwner, fence,
                 response.diagnostics) { [self] result in
      precondition(Thread.isMainThread)
      response.framePending = false
      defer { (try? result.get())?.close() }
      guard operation === current, response.fence === fence, fence.isCurrent, retained(current) else {
        completion(.failure(.cancelled)); return
      }
      switch result {
      case .failure(let failure):
        response.diagnostics.fail(failure.diagnosticReason)
        completion(.failure(failure))
        if failure == .storage { fail(current, .storage) }
      case .success(let frame):
        guard native.foreground() else { completion(.failure(.inactive)); return }
        guard let modules = frame.typedData() else { completion(.failure(.native)); return }
        completion(.success([
          "version": 1, "id": id, "displayId": displayId,
          "index": index, "count": frame.count, "size": frame.size, "modules": modules,
        ]))
      }
    }
  }

  /// Hides at once. The answer waits for a frame worker that still runs.
  func concealResponse(id: String, displayId: String, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let response = current.response else {
      completion(.success(["version": 1, "id": id, "status": "absent"])); return
    }
    guard response.displayId == displayId else { completion(.failure(.cancelled)); return }
    hide(response)
    native.request(VAULT_LIFECYCLE_ROUND_HIDE, 0) { reply in
      completion(reply == VAULT_LIFECYCLE_REPLY_STORAGE ? .failure(.storage) :
        .success(["version": 1, "id": id, "status": "hidden"]))
    }
  }

  func redisplayResponse(id: String, completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard let current = operation, current.id == id, let response = current.response else {
      completion(.failure(.cancelled)); return
    }
    guard current.scan == nil, !response.framePending, response.metadata == nil, retained(current) else {
      completion(.failure(.busy)); return
    }
    guard native.foreground() else { completion(.failure(.inactive)); return }
    let fence = IOSSigningRoundFrameFence()
    response.fence = fence
    native.redisplay(response.handle.value, current.storageOwner, response.diagnostics) { [self] result in
      guard operation === current, current.scan == nil, response.fence === fence, fence.isCurrent else {
        (try? result.get())?.close(); completion(.failure(.busy)); return
      }
      completion(present(result, on: response).map { descriptor(current, response, $0) })
    }
  }

  private func descriptor(_ current: Operation, _ response: Response, _ displayId: String) -> [String: Any] {
    ["version": 1, "id": current.id, "phase": "response", "displayId": displayId,
     "canonicalBytes": response.identity.canonicalBytes,
     "frameCount": response.identity.frameCount, "coarserFrameCounts": response.identity.coarserFrameCounts,
     "repairFrameCount": response.identity.repairFrameCount]
  }

  private static func same(_ lhs: VaultRoundResponseHandle, _ rhs: VaultRoundResponseHandle) -> Bool {
    IOSSharedSpendBytes.sameToken(lhs.display, rhs.display) &&
      IOSSharedSpendBytes.sameToken(lhs.acknowledgement, rhs.acknowledgement)
  }
}

private extension Result where Failure == IOSVaultFailure {
  var refusal: IOSVaultFailure? { if case .failure(let failure) = self { return failure }; return nil }
}
