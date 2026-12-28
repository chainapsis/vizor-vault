import Darwin
import Foundation

enum IOSWalletOrphanState: Equatable {
  case absent, rootOnly, documentOnly, both, prepareOnly
  case custodyMissing, interruptedSetup, corrupt, unavailable, uncertain
}

enum IOSWalletSettlement: UInt8, Equatable {
  case unchanged = 0, committedChanged = 1, uncertain = 2, unknown = 3
}

enum IOSWalletDraftAdditionError: Error, Equatable {
  /// The candidate document was not published and an authenticated exact reread
  /// confirmed the pre-commit snapshot, so the original Rust draft remains retryable.
  case retryablePrecommitStorage
}

private enum IOSWalletPrecommitFailure: Error {
  case noDocumentWrite, retirementRefused
}

/// Owns the native reserve -> durable counter -> probe -> durable files -> ACK sequence.
/// It never presents UI and never returns before Rust has accepted the exact readback.
final class IOSMultiWalletStore {
  let roots: IOSWalletRootStore
  private let clock: () throws -> Data
  private let monotonicNow: () -> TimeInterval
  private let authenticateBiometricEnrollment:
    (IOSWalletCredentialIdentity, @escaping () -> Bool,
     ((IOSVaultBiometrics.Presentation) throws -> Void)?) throws -> Bool
  private let signingPolicyReader:
    (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy
  private let bindBiometricEnrollment: (
    IOSVaultBiometrics.PendingEnrollment, IOSWalletCredentialIdentity, () -> Bool
  ) throws -> Void
  private let retireBiometricEnrollment: (IOSWalletCredentialIdentity) throws -> Void
  private let ensureSecurityLog: () -> Bool
  var onClearedFailures: (() -> Void)?

  static func resultHasRequiredCredentialIdentity(
    outcome: IOSWalletOutcome,
    identity: IOSWalletCredentialIdentity?,
    identityRequired: Bool
  ) -> Bool {
    outcome != .ok || !identityRequired || identity != nil
  }
  private let ackDeadline = IOSProtectedAction.cleanupSeconds
  private let rootInspectionLock = NSRecursiveLock()
  #if DEBUG
  var testAfterSetupDocumentCommit: (() -> Void)?
  /// Counts native command 5 (selected payload/seed derivation) calls for tests.
  private(set) var testSelectedPayloadReads = 0
  #endif

  init(
    roots: IOSWalletRootStore = IOSWalletRootStore(),
    clock: @escaping () throws -> Data = IOSWalletNative.clock,
    monotonicNow: @escaping () -> TimeInterval = IOSMonotonicClock.now,
    authenticateBiometricEnrollment: ((
      IOSWalletCredentialIdentity, @escaping () -> Bool
    ) throws -> Bool)? = nil,
    signingPolicyReader: @escaping (IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy = {
      try IOSVaultBiometrics.shared.signingPolicy($0)
    },
    bindBiometricEnrollment: @escaping (
      IOSVaultBiometrics.PendingEnrollment, IOSWalletCredentialIdentity, () -> Bool
    ) throws -> Void = {
      try IOSVaultBiometrics.shared.bind($0, to: $1, current: $2)
    },
    retireBiometricEnrollment: @escaping (IOSWalletCredentialIdentity) throws -> Void = {
      try IOSVaultBiometrics.shared.retire($0)
    },
    ensureSecurityLog: @escaping () -> Bool = {
      IOSWalletSecurityLog.shared.ensureInstalled()
    }
  ) {
    self.roots = roots
    self.clock = clock
    self.monotonicNow = monotonicNow
    if let authenticateBiometricEnrollment {
      self.authenticateBiometricEnrollment = { identity, current, _ in
        try authenticateBiometricEnrollment(identity, current)
      }
    } else {
      self.authenticateBiometricEnrollment = { identity, current, willPrompt in
        try IOSVaultBiometrics.shared.authenticateIfEnabled(
          identity, current: current, willPrompt: willPrompt)
      }
    }
    self.signingPolicyReader = signingPolicyReader
    self.bindBiometricEnrollment = bindBiometricEnrollment
    self.retireBiometricEnrollment = retireBiometricEnrollment
    self.ensureSecurityLog = ensureSecurityLog
  }

  private struct CommitReply {
    let outcome: IOSWalletOutcome
    let settlement: IOSWalletSettlement?
  }

  private func requireStorage() throws {
    guard IOSWalletStorage.shared.ensureInstalled() else { throw IOSVaultFailure.unavailable }
  }

  private func observe(_ rootFact: UInt8) throws -> (state: IOSWalletOrphanState, flags: UInt8) {
    try requireStorage()
    let reply = try IOSWalletNative.observe(rootFact: rootFact)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 2 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra { bytes in
      let state: IOSWalletOrphanState
      switch bytes[0] {
      case 0: state = .absent
      case 1: state = .prepareOnly
      case 2: state = .rootOnly
      case 3: state = .documentOnly
      case 4: state = .both
      case 5: state = .custodyMissing
      case 6: state = .interruptedSetup
      case 7: state = .corrupt
      case 8: state = .unavailable
      case 9: state = .uncertain
      default: state = .unavailable
      }
      return (state, bytes[1])
    }
  }

  private func documentOccupied() throws -> Bool {
    let reply = try IOSWalletNative.documentHint()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 1 else {
      if reply.outcome == IOSWalletOutcome.storage.rawValue { throw IOSVaultFailure.storage }
      if reply.outcome == IOSWalletOutcome.stale.rawValue { throw IOSVaultFailure.cancelled }
      throw IOSVaultFailure.corrupt
    }
    return try reply.withExtra { bytes in
      guard bytes[0] <= 1 else { throw IOSVaultFailure.corrupt }
      return bytes[0] == 1
    }
  }

  private func requireDocument() throws {
    let observed = try observe(1)
    if observed.flags & 0x02 != 0 { return }
    switch observed.state {
    case .custodyMissing, .documentOnly: throw IOSVaultFailure.custodyMissing
    case .corrupt: throw IOSVaultFailure.custodyCorrupt
    default: throw IOSVaultFailure.storage
    }
  }

  private func authenticateStoredDocument(root: UnsafeBufferPointer<UInt8>) throws {
    let validationClock = try clock()
    let checked = try IOSWalletNative.validate(root: root, clock: validationClock)
    defer { checked.close() }
    guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
      switch IOSWalletOutcome(rawValue: checked.outcome) {
      case .pending?: throw IOSVaultFailure.busy
      case .storage?: throw IOSVaultFailure.storage
      case .corrupt?: throw IOSVaultFailure.custodyCorrupt
      default: throw IOSVaultFailure.custodyCorrupt
      }
    }
  }

  private func acknowledge(
    token: Data,
    current: () -> Bool,
    documentChanged: Bool = false,
    verificationOnly: Bool = false
  ) throws -> IOSWalletAttemptResult {
    let deadline = IOSMonotonicClock.now() + ackDeadline
    do {
      while true {
        guard current() else {
          throw documentChanged ? IOSVaultFailure.storage : .cancelled
        }
        let acknowledged = try IOSWalletNative.acknowledge(token: token)
        guard let outcome = IOSWalletOutcome(rawValue: acknowledged.outcome) else {
          acknowledged.close(); throw IOSVaultFailure.storage
        }
        if outcome == .pending {
          acknowledged.close()
          guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.storage }
          Thread.sleep(forTimeInterval: 0.01)
          continue
        }
        if verificationOnly, outcome == .ok {
          guard !acknowledged.hasToken, acknowledged.extraCount == 0,
                acknowledged.waitMs == 0 else {
            acknowledged.close()
            throw IOSVaultFailure.storage
          }
        }
        let result = IOSWalletAttemptResult(
          outcome: outcome, delayMilliseconds: acknowledged.waitMs,
          continuation: acknowledged.hasToken ? acknowledged.token : Data())
        acknowledged.close()
        if documentChanged, outcome != .ok { throw IOSVaultFailure.storage }
        if outcome == .ok { onClearedFailures?() }
        return result
      }
    } catch {
      if documentChanged { lockAfterUncertainMutation() }
      throw IOSVaultFailure.storage
    }
  }

  private func observationState() throws -> IOSWalletOrphanState {
    rootInspectionLock.lock()
    defer { rootInspectionLock.unlock() }
    let present = try roots.presentForObservation()
    let observed = try observe(present ? 1 : 0)
    if present {
      // Keep the unclaimed-root read check: an occupied document stays
      // metadata-only; empty/document-less states validate the fresh root and
      // any stored document with command 8 before admitting setup.
      if observed.state == .both {
        if try documentOccupied() { return .both }
      }
      let validationClock = observed.flags & 0x02 != 0 ? try clock() : Data()
      try roots.withFreshRootForObservation { root in
        let checked = try IOSWalletNative.validate(root: root, clock: validationClock)
        defer { checked.close() }
        guard checked.outcome == IOSWalletOutcome.ok.rawValue else {
          throw IOSWalletRootObservationError(failure: .custodyCorrupt, issue: .keychainCorrupt)
        }
      }
    }
    return observed.state
  }

  func state() throws -> IOSWalletOrphanState {
    do {
      return try observationState()
    } catch let failure as IOSWalletRootObservationError {
      throw failure.failure
    }
  }

  func observation() -> IOSVaultInventoryObservation {
    do {
      switch try observationState() {
      case .absent, .prepareOnly, .rootOnly:
        return IOSVaultInventoryObservation(.empty)
      case .both:
        return try documentOccupied()
          ? IOSVaultInventoryObservation(.locked, recoveryEligible: true)
          : IOSVaultInventoryObservation(.empty)
      case .documentOnly, .custodyMissing:
        return IOSVaultInventoryObservation(.missing, .keychainMissing)
      case .corrupt:
        return IOSVaultInventoryObservation(.corrupt)
      case .interruptedSetup, .unavailable, .uncertain:
        return IOSVaultInventoryObservation(.unavailable)
      }
    } catch let failure as IOSWalletRootObservationError {
      return IOSVaultInventoryObservation(.unavailable, failure.issue)
    } catch let failure as IOSVaultFailure {
      return IOSVaultInventoryObservation(
        failure == .corrupt || failure == .custodyCorrupt ? .corrupt : .unavailable)
    } catch {
      return IOSVaultInventoryObservation(.unavailable)
    }
  }

  func capacityReached() throws -> Bool {
    try requireStorage()
    // Ask the Keychain only whether the root metadata exists; capacity never
    // reads root bytes and never assumes an absent root.
    let present: Bool
    do {
      present = try roots.presentForObservation()
    } catch let failure as IOSWalletRootObservationError {
      throw failure.failure
    }
    let observed = try observe(present ? 1 : 0)
    if observed.flags & 0x02 == 0 {
      switch observed.state {
      case .absent, .prepareOnly, .rootOnly: return false
      case .corrupt: throw IOSVaultFailure.custodyCorrupt
      case .documentOnly, .custodyMissing: throw IOSVaultFailure.custodyMissing
      case .unavailable, .uncertain, .interruptedSetup: throw IOSVaultFailure.unavailable
      case .both: throw IOSVaultFailure.custodyCorrupt
      }
    }
    let reply = try IOSWalletNative.capacityHint()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 1 else {
      throw IOSVaultFailure.corrupt
    }
    return try reply.withExtra {
      guard $0[0] <= 1 else { throw IOSVaultFailure.corrupt }
      return $0[0] == 1
    }
  }

  /// Creates only the root and authenticated empty document. Adding wallet material
  /// remains a separate durable attempt and cannot be published by this method.
  func prepareEmptyStore() throws {
    let orphanState = try state()
    switch orphanState {
    case .both: return
    case .prepareOnly, .absent:
      let generated = try IOSWalletNative.generateRoot()
      defer { generated.close() }
      guard generated.outcome == IOSWalletOutcome.ok.rawValue,
            generated.extraCount == IOSWalletRootQueries.recordBytes else {
        throw IOSVaultFailure.storage
      }
      let installed = try roots.add(generated)
      let storeId = try generated.withExtra { root -> Data in
        guard root.count == IOSWalletRootQueries.recordBytes, let base = root.baseAddress else {
          throw IOSVaultFailure.storage
        }
        return Data(bytes: base.advanced(by: 16), count: 16)
      }
      guard installed == storeId else { throw IOSVaultFailure.storage }
      let created = try generated.withExtra { try IOSWalletNative.createEmptyDocument(root: $0) }
      defer { created.close() }
      guard created.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.storage }
      return
    case .rootOnly:
      try finishPreparedRootSetup()
      return
    case .documentOnly, .custodyMissing:
      throw IOSVaultFailure.custodyMissing
    case .interruptedSetup, .corrupt:
      throw IOSVaultFailure.corrupt
    case .unavailable, .uncertain:
      throw IOSVaultFailure.unavailable
    }
  }

  /// Recovery entry may be retried only when the writer still proves that no
  /// custody document or auxiliary attempt record exists and no rename is uncertain.
  func prepareEmptyStoreForRecoveryEntry() throws {
    do {
      try prepareEmptyStore()
    } catch let failure as IOSVaultFailure where failure == .storage {
      if let observed = try? state(),
         [.absent, .prepareOnly, .rootOnly].contains(observed) {
        throw IOSVaultFailure.unavailable
      }
      throw failure
    }
  }

  /// Finishes setup after Keychain add completed before the document write.
  private func finishPreparedRootSetup() throws {
    guard try observationState() == .rootOnly else { throw IOSVaultFailure.storage }
    try roots.withFreshRootForObservation { root in
      let checked = try IOSWalletNative.validate(root: root, clock: Data())
      defer { checked.close() }
      guard checked.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.custodyCorrupt }
      let empty = try IOSWalletNative.createEmptyDocument(root: root)
      defer { empty.close() }
      guard empty.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.storage }
    }
  }

  private func parseSettlement(_ reply: IOSWalletReply) throws -> IOSWalletSettlement? {
    if reply.extraCount == 0 { return nil }
    guard reply.extraCount == 1 else { throw IOSVaultFailure.storage }
    return try reply.withExtra { IOSWalletSettlement(rawValue: $0[0]) }
  }

  private func commitStaged(token: Data, current: () -> Bool) throws -> CommitReply {
    guard current() else { throw IOSVaultFailure.cancelled }
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard current() else { throw IOSVaultFailure.cancelled }
      let reply = try IOSWalletNative.commit(token: token)
      guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
        reply.close(); throw IOSVaultFailure.storage
      }
      if outcome == .pending {
        reply.close()
        guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.storage }
        Thread.sleep(forTimeInterval: 0.01)
        continue
      }
      let settlement = try parseSettlement(reply)
      reply.close()
      return CommitReply(outcome: outcome, settlement: settlement)
    }
  }

  private func commitFailure(_ committed: CommitReply) -> IOSVaultFailure {
    switch committed.settlement {
    case .unchanged?:
      return committed.outcome == .stale ? .cancelled : .storage
    default:
      return .storage
    }
  }

  private func cancelSettlement(_ token: Data) -> IOSWalletSettlement? {
    guard token.count == 32, token.contains(where: { $0 != 0 }) else { return nil }
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      do {
        let reply = try IOSWalletNative.cancel(token: token)
        guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
          reply.close(); return nil
        }
        if outcome == .pending {
          reply.close()
          guard IOSMonotonicClock.now() < deadline else { return nil }
          Thread.sleep(forTimeInterval: 0.01)
          continue
        }
        let settlement = try parseSettlement(reply)
        reply.close()
        // The settlement byte is read before outcome classification; any
        // non-ok outcome remains nil to every caller, never proof.
        return outcome == .ok ? settlement : nil
      } catch { return nil }
    }
  }

  /// Reports the cancel settlement without hiding an uncertain/missing byte.
  func cancelChange(_ token: Data) -> IOSWalletSettlement? {
    guard token.count == 32, token.contains(where: { $0 != 0 }) else { return nil }
    return cancelSettlement(token)
  }

  /// Releases only tokens that cannot have written a document. An empty
  /// or all-zero handle is already released.
  func release(_ token: Data) throws {
    if token.isEmpty || token.allSatisfy({ $0 == 0 }) { return }
    guard token.count == 32 else { throw IOSVaultFailure.invalidInput }
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      let reply = try IOSWalletNative.cancel(token: token)
      guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
        reply.close(); throw IOSVaultFailure.storage
      }
      if outcome == .pending {
        reply.close()
        guard IOSMonotonicClock.now() < deadline else { throw IOSVaultFailure.busy }
        Thread.sleep(forTimeInterval: 0.01)
        continue
      }
      let settlement = try parseSettlement(reply)
      reply.close()
      if outcome == .ok {
        switch settlement {
        case .unchanged?, .committedChanged?, .unknown?: return
        default:
          lockAfterUncertainMutation(); throw IOSVaultFailure.storage
        }
      }
      if outcome == .stale { throw IOSVaultFailure.cancelled }
      lockAfterUncertainMutation(); throw IOSVaultFailure.storage
    }
  }

  func signingPolicy(
    for identity: IOSWalletCredentialIdentity,
    selectedSession: IOSWalletSelectionSession
  ) throws -> IOSSigningAuthorizationPolicy {
    guard try selectionSession() == selectedSession,
          try selectedCredentialIdentity() == identity else {
      throw IOSVaultFailure.cancelled
    }
    let policy = try signingPolicyReader(identity)
    guard try selectionSession() == selectedSession,
          try selectedCredentialIdentity() == identity else {
      throw IOSVaultFailure.cancelled
    }
    return policy
  }

  #if DEBUG
  /// Durably settle one duplicate check, returning an exact process-local
  /// continuation. An interactive setup keeps no raw PIN or Root64 after this call.
  func authorizeDraftPIN(
    _ pin: IOSWalletPIN, interactiveSetup: Bool, current: @escaping () -> Bool
  ) throws -> IOSWalletAttemptResult {
    guard pin.isComplete, current() else { throw IOSVaultFailure.invalidInput }
    try requireDocument()
    var pendingToken = Data()
    var commitAttempted = false
    var committedSettlement: IOSWalletSettlement?
    do {
      return try roots.withFreshRoot { root in
        guard current() else { throw IOSVaultFailure.cancelled }
        try authenticateStoredDocument(root: root)
        let reserved = try IOSWalletNative.reserveAction(
          root: root, clock: try clock(), kind: Data(interactiveSetup ? [6, 1] : [6]))
        defer { reserved.close() }
        guard let reserveOutcome = IOSWalletOutcome(rawValue: reserved.outcome) else {
          throw IOSVaultFailure.storage
        }
        if reserveOutcome == .delayed, !reserved.counter.isEmpty {
          return IOSWalletAttemptResult(
            outcome: .delayed, delayMilliseconds: reserved.waitMs, continuation: Data())
        }
        guard reserveOutcome == .ok, reserved.hasToken else {
          return IOSWalletAttemptResult(
            outcome: reserveOutcome, delayMilliseconds: reserved.waitMs,
            continuation: reserved.hasToken ? reserved.token : Data())
        }
        pendingToken = reserved.token
        guard current() else { throw IOSVaultFailure.cancelled }
        let authorized = try pin.withBytes { pinBytes in
          try IOSWalletNative.probe(
            root: root, pin: pinBytes, material: .init(start: nil, count: 0),
            clock: try clock(), token: reserved.token)
        }
        defer { authorized.close() }
        guard authorized.outcome == IOSWalletOutcome.pending.rawValue,
              authorized.hasToken else { throw IOSVaultFailure.storage }
        pendingToken = authorized.token
        commitAttempted = true
        let committed = try commitStaged(token: authorized.token, current: current)
        committedSettlement = committed.settlement
        if committed.outcome != .ok {
          guard committed.settlement == .unchanged else {
            pendingToken.removeAll(keepingCapacity: false)
            lockAfterUncertainMutation()
            throw IOSVaultFailure.storage
          }
          if committed.outcome == .storage {
            throw IOSWalletDraftAdditionError.retryablePrecommitStorage
          }
          throw commitFailure(committed)
        }
        guard committed.settlement == .unchanged || committed.settlement == .committedChanged else {
          pendingToken.removeAll(keepingCapacity: false)
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
        let authorization = try acknowledge(
          token: authorized.token, current: current, documentChanged: false)
        pendingToken.removeAll(keepingCapacity: false)
        return IOSWalletAttemptResult(
          outcome: authorization.outcome,
          delayMilliseconds: authorization.delayMilliseconds,
          continuation: authorization.continuation)
      }
    } catch {
      let primaryFailure = error
      if !pendingToken.isEmpty {
        let settlement = cancelSettlement(pendingToken)
        let unknownSafe = settlement == .unknown && !commitAttempted
        if settlement != .unchanged && !unknownSafe {
          lockAfterUncertainMutation()
          throw IOSVaultFailure.storage
        }
      }
      throw primaryFailure
    }
  }
  #endif

  /// Executes one Rust-ordered `VAULT_SETUP_WORK_*` step and returns `(status, bytes)`.
  /// Save/release steps delegate to Rust `vault_setup_save` so settlement translation
  /// and create/restore origin stay owned by Rust.
  func executeSetupSaveWork(
    ticket: UInt64,
    revision: UInt32,
    work: UInt32,
    input: IOSWalletBytes,
    biometricEnrollment: IOSVaultBiometrics.PendingEnrollment?,
    current: @escaping () -> Bool
  ) -> (status: UInt32, bytes: IOSWalletBytes) {
    let empty = { IOSWalletBytes(count: 0) }
    switch work {
    case VAULT_SETUP_WORK_SAVE_PREPARE, VAULT_SETUP_WORK_SAVE_STAGE,
         VAULT_SETUP_WORK_SAVE_COMMIT, VAULT_SETUP_WORK_SAVE_ACK,
         VAULT_SETUP_WORK_SAVE_RELEASE, VAULT_SETUP_WORK_RELEASE_GRANT:
      let needsRoot = work == VAULT_SETUP_WORK_SAVE_PREPARE || work == VAULT_SETUP_WORK_SAVE_STAGE
      do {
        let invoke: (UnsafeBufferPointer<UInt8>) throws -> (UInt32, IOSWalletBytes) = { root in
          guard !needsRoot || current() else { return (VAULT_SETUP_WORK_RESULT_FAILED, empty()) }
          let os: Data
          if work == VAULT_SETUP_WORK_SAVE_PREPARE {
            os = try self.clock()
          } else if work == VAULT_SETUP_WORK_SAVE_STAGE {
            os = Data(IOSVaultSetupMonth.local().utf8)
          } else {
            os = Data()
          }
          let buffer: VaultMobileBuffer = os.withUnsafeBytes { osRaw in
            let osPtr = osRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
            return vault_setup_save(
              ticket, revision, work,
              root.baseAddress, root.count,
              osPtr, os.count)
          }
          defer {
            if let p = buffer.data, buffer.len > 0 { _ = memset_s(p, buffer.len, 0, buffer.len) }
            vault_mobile_free(buffer)
          }
          guard let data = buffer.data, (4...53).contains(buffer.len) else {
            return (VAULT_SETUP_WORK_RESULT_STORAGE, empty())
          }
          let raw = UnsafeBufferPointer(start: data, count: buffer.len)
          let status = (UInt32(raw[0]) << 24) | (UInt32(raw[1]) << 16)
            | (UInt32(raw[2]) << 8) | UInt32(raw[3])
          let payloadLen = buffer.len - 4
          let payload = IOSWalletBytes(count: payloadLen)
          if payloadLen > 0 {
            payload.pointer.update(from: data.advanced(by: 4), count: payloadLen)
          }
          if status == VAULT_SETUP_WORK_RESULT_OK {
            self.onClearedFailures?()
          }
          return (status, payload)
        }
        if needsRoot {
          return try roots.withFreshRoot(invoke)
        }
        return try invoke(UnsafeBufferPointer(start: nil, count: 0))
      } catch {
        return (VAULT_SETUP_WORK_RESULT_STORAGE, empty())
      }
    case VAULT_SETUP_WORK_BIOMETRIC_BIND:
      guard input.count == 17 else { return (VAULT_SETUP_WORK_RESULT_FAILED, empty()) }
      guard let biometricEnrollment else { return (VAULT_SETUP_WORK_RESULT_SKIPPED, empty()) }
      do {
        let identity = try input.withBytes { try IOSWalletCredentialIdentity($0) }
        try bindBiometricEnrollment(biometricEnrollment, identity, current)
        return (VAULT_SETUP_WORK_RESULT_OK, empty())
      } catch {
        return (VAULT_SETUP_WORK_RESULT_FAILED, empty())
      }
    case VAULT_SETUP_WORK_BIOMETRIC_RETIRE:
      guard input.count == 17 else { return (VAULT_SETUP_WORK_RESULT_FAILED, empty()) }
      do {
        let identity = try input.withBytes { try IOSWalletCredentialIdentity($0) }
        try retireBiometricEnrollment(identity)
        return (VAULT_SETUP_WORK_RESULT_OK, empty())
      } catch {
        return (VAULT_SETUP_WORK_RESULT_STORAGE, empty())
      }
    default:
      return (VAULT_SETUP_WORK_RESULT_FAILED, empty())
    }
  }

  func selectedPresentation() throws -> IOSWalletPresentation {
    try requireStorage()
    let reply = try IOSWalletNative.selectedPresentation()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 149 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra(IOSWalletPresentation.init)
  }

  func selectionSession() throws -> IOSWalletSelectionSession {
    try requireStorage()
    let reply = try IOSWalletNative.selectionSession()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 8 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra { try IOSWalletSelectionSession(Data($0)) }
  }

  func selectedCredentialIdentity() throws -> IOSWalletCredentialIdentity {
    try requireStorage()
    let reply = try IOSWalletNative.selectedCredentialIdentity()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 17 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra(IOSWalletCredentialIdentity.init)
  }

  static func decodeDisplayIdentity(_ bytes: UnsafeBufferPointer<UInt8>) throws -> (shortId: String, avatar: Int, name: String) {
    guard bytes.count > 10, let name = String(bytes: bytes.dropFirst(10), encoding: .utf8) else { throw IOSVaultFailure.corrupt }
    return (String(decoding: bytes.prefix(9), as: UTF8.self), Int(bytes[9]), name)
  }

  func selectedDisplayIdentity(session: IOSWalletSelectionSession, generation: UInt64) throws -> (shortId: String, avatar: Int, name: String) {
    guard generation > 0 else { throw IOSVaultFailure.invalidInput }
    try requireStorage()
    var little = generation.littleEndian
    let bytes = withUnsafeBytes(of: &little) { Data($0) }
    let reply = try IOSWalletNative.selectedDisplayIdentity(session: session.bytes, generation: bytes)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue else { throw IOSVaultFailure.cancelled }
    return try reply.withExtra(Self.decodeDisplayIdentity)
  }

  func selectedWalletSummary(session: IOSWalletSelectionSession) throws -> (number: Int, count: Int) {
    try requireStorage()
    let reply = try IOSWalletNative.selectedWalletSummary(session: session.bytes)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 2 else {
      throw IOSVaultFailure.cancelled
    }
    return try reply.withExtra { bytes in
      guard (1...5).contains(bytes[0]), (1...5).contains(bytes[1]) else {
        throw IOSVaultFailure.corrupt
      }
      return (Int(bytes[0]), Int(bytes[1]))
    }
  }

  func selectedBinding(networkToken: Data = Data()) throws -> IOSWalletBytes {
    try requireStorage()
    let reply = try IOSWalletNative.selectedBinding(token: networkToken)
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue, reply.extraCount == 32 else {
      throw reply.outcome == IOSWalletOutcome.stale.rawValue ? IOSVaultFailure.cancelled : .storage
    }
    return try reply.withExtra { source in
      guard let pointer = source.baseAddress else { throw IOSVaultFailure.storage }
      let binding = IOSWalletBytes(count: source.count)
      binding.pointer.update(from: pointer, count: source.count)
      return binding
    }
  }

  /// A fresh root read produces one ephemeral canonical 80-byte payload for the
  /// existing signing/phrase primitives. The root itself is never validated as seed.
  func withSelectedPayload<T>(
    current: @escaping () -> Bool,
    readIntent: Data = Data(),
    authorizationIntent: Data = Data(),
    authorizationGrant: Data = Data(),
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    let authorized = authorizationIntent.count == 33 &&
      IOSSelectedReauthorizationPurpose(rawValue: authorizationIntent[0]) != nil &&
      authorizationGrant.count == 32 &&
      authorizationGrant.contains(where: { $0 != 0 })
    guard (readIntent.isEmpty && authorized) ||
            (authorizationIntent.isEmpty && authorizationGrant.isEmpty) else {
      throw IOSVaultFailure.invalidInput
    }
    try requireDocument()
    return try roots.withFreshRoot { root in
      guard current() else { throw IOSVaultFailure.cancelled }
      try authenticateStoredDocument(root: root)
      #if DEBUG
      testSelectedPayloadReads += 1
      #endif
      let selected: IOSWalletReply
      if authorized {
        selected = try authorizationIntent.withUnsafeBytes { intentBytes in
          try IOSWalletNative.authorizedRead(
            root: root, intent: intentBytes.bindMemory(to: UInt8.self),
            grant: authorizationGrant)
        }
      } else {
        selected = try IOSWalletNative.selectedRead(root: root, networkToken: readIntent)
      }
      defer { selected.close() }
      // Revoked selection authority is not evidence of damaged custody on disk.
      guard let outcome = IOSWalletOutcome(rawValue: selected.outcome) else {
        throw IOSVaultFailure.native
      }
      guard outcome == .ok else { throw Self.failure(for: outcome) }
      guard selected.extraCount == IOSVaultQueries.payloadBytes else {
        throw IOSVaultFailure.custodyCorrupt
      }
      return try selected.withExtra { payload in
        guard current() else { throw IOSVaultFailure.cancelled }
        let result = try body(payload)
        guard current() else { throw IOSVaultFailure.cancelled }
        return result
      }
    }
  }

  func readRootRecordForRust(
    reportAuthDenial: Bool = false,
    _ body: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    try roots.withFreshRoot(reportAuthDenial: reportAuthDenial) { root in
      try authenticateStoredDocument(root: root)
      try body(root)
    }
  }

  func readPolicyForRust(
    _ identity: IOSWalletCredentialIdentity
  ) throws -> (enrolled: Bool, policy: UInt32) {
    #if DEBUG
    if let testReadPolicyForRust { return try testReadPolicyForRust(identity) }
    #endif
    let settings = try IOSVaultBiometrics.shared.signingSettings(identity)
    let policy = settings.biometricEnabled && settings.policy == .credentialThenBiometrics
      ? VAULT_CREDENTIAL_SIGNING_POLICY_THEN_BIOMETRICS
      : VAULT_CREDENTIAL_SIGNING_POLICY_CREDENTIAL
    return (enrolled: settings.biometricEnabled, policy: policy)
  }

  func evaluateBiometricForRust(
    _ identity: IOSWalletCredentialIdentity,
    current: @escaping () -> Bool
  ) -> UInt32 {
    #if DEBUG
    if let testEvaluateBiometricForRust { return testEvaluateBiometricForRust(identity, current) }
    #endif
    return IOSVaultBiometrics.shared.evaluateForRust(identity, current: current)
  }

  #if DEBUG
  var testReadPolicyForRust: ((IOSWalletCredentialIdentity) throws -> (enrolled: Bool, policy: UInt32))?
  var testEvaluateBiometricForRust: ((IOSWalletCredentialIdentity, @escaping () -> Bool) -> UInt32)?
  #endif

  func retireBiometricForRust(_ identity: IOSWalletCredentialIdentity) throws {
    try retireBiometricEnrollment(identity)
  }

  func ensureSecurityLogForRust() -> Bool {
    ensureSecurityLog()
  }

  func lock() throws {
    try requireStorage()
    let reply = try IOSWalletNative.lockReply()
    defer { reply.close() }
    guard reply.outcome == IOSWalletOutcome.ok.rawValue else {
      throw reply.outcome == IOSWalletOutcome.pending.rawValue ? IOSVaultFailure.busy : .storage
    }
  }

  func lockUntilSettled(current: () -> Bool = { true }) throws {
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard current() else { throw IOSVaultFailure.cancelled }
      do {
        try lock()
        return
      } catch IOSVaultFailure.busy where IOSMonotonicClock.now() < deadline {
        Thread.sleep(forTimeInterval: 0.01)
      } catch {
        throw error
      }
    }
  }

  #if DEBUG
  func additionFixtureDeadline() throws -> TimeInterval {
    try requireStorage()
    return IOSMonotonicClock.now() + ackDeadline
  }
  #endif

  /// Claims the one pending Rust setup permission for this occupied-store
  /// recovery entry. Rust remains the authority for later kind-6 reservation.
  func claimAdditionRecovery() throws -> Data {
    try requireStorage()
    let reply = try IOSWalletNative.claimAdditionRecovery()
    defer { reply.close() }
    guard let outcome = IOSWalletOutcome(rawValue: reply.outcome) else {
      throw IOSVaultFailure.storage
    }
    guard outcome == .ok else { throw Self.failure(for: outcome) }
    guard reply.extraCount == 8 else { throw IOSVaultFailure.storage }
    return try reply.withExtra { Data($0) }
  }

  private func lockAfterUncertainMutation() {
    let deadline = IOSMonotonicClock.now() + ackDeadline
    while true {
      guard let reply = try? IOSWalletNative.lockReply() else { return }
      let outcome = IOSWalletOutcome(rawValue: reply.outcome)
      reply.close()
      if outcome == .ok { return }
      guard outcome == .pending, IOSMonotonicClock.now() < deadline else { return }
      Thread.sleep(forTimeInterval: 0.01)
    }
  }

  static func failure(for outcome: IOSWalletOutcome) -> IOSVaultFailure {
    switch outcome {
    case .mismatch: return .denied
    case .duplicate: return .alreadyExists
    case .full: return .resourceLimit
    case .delayed: return .busy
    case .storage: return .storage
    case .stale: return .cancelled
    case .pending: return .busy
    case .invalid: return .invalidInput
    case .corrupt: return .custodyCorrupt
    case .ok: return .native
    }
  }
}
