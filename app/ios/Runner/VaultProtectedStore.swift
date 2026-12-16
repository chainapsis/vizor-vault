import Darwin
import Foundation
import LocalAuthentication
import Security

/// The native-selected protocol network (`vault_signer_network` wire values).
/// Only explicit Settings activation changes it; QR data never selects it.
enum IOSVaultNetwork: UInt32 {
  case mainnet = 1, testnet = 2

  var label: String { self == .mainnet ? "mainnet" : "testnet" }

  static var selected: IOSVaultNetwork {
    guard let network = IOSVaultNetwork(rawValue: vault_signer_network()) else {
      preconditionFailure("The native library selects exactly one supported network.")
    }
    return network
  }
}

/// Owns exactly one Rust allocation; secret buffers are freed and wiped by Rust.
final class IOSNativeVaultBuffer {
  let status: UInt32
  private let lock = NSLock()
  private var allocation: VaultMobileBuffer

  init(_ result: VaultNativeFinishResult) {
    status = result.status
    allocation = result.response
  }

  init(_ result: VaultNativeDisplayResult) {
    status = result.status
    allocation = result.display
  }

  init(_ result: VaultRoundDisplayResult) {
    status = result.status
    allocation = result.metadata_json
  }

  deinit { close() }

  func close() {
    lock.lock()
    let owned = allocation
    allocation = VaultMobileBuffer(data: nil, len: 0)
    lock.unlock()
    vault_mobile_free(owned)
  }

  var isEmptyAllocation: Bool {
    lock.lock(); defer { lock.unlock() }
    return allocation.data == nil && allocation.len == 0
  }

  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? {
    lock.lock()
    defer { lock.unlock() }
    guard status == 0, let pointer = allocation.data, allocation.len > 0 else { return nil }
    return body(UnsafeBufferPointer(start: pointer, count: allocation.len))
  }

  func publicResult(
    _: IOSVaultCoordinator.StoreAccess, maximumBytes: Int = 70 * 1024
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    publicResult(maximumBytes: maximumBytes)
  }

  fileprivate func publicResult(maximumBytes: Int) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard status == 0 else {
      guard allocation.data == nil, allocation.len == 0 else { return .failure(.native) }
      switch status {
      // These results come from account export and render, which read no protected
      // record, so 3 cannot mean custody that fails to derive its identity.
      case 3: return .failure(.bindingMismatch)
      case 5: return .failure(.expired)
      case 11: return .failure(.networkMismatch)

      default: return .failure(.native)
      }
    }
    guard withBytes({ $0.count <= maximumBytes }) == true else { return .failure(.native) }
    return .success(.display(IOSVaultDisplayBuffer(self)))
  }
}

/// Presentation borrows the exact Rust allocation. Discard, timeout and
/// inactivity make this same handle unreadable; there is no Data-copy getter.
final class IOSVaultDisplayBuffer {
  private let buffer: IOSNativeVaultBuffer
  fileprivate init(_ buffer: IOSNativeVaultBuffer) { self.buffer = buffer }
  func withBytes<T>(_ body: (UnsafeBufferPointer<UInt8>) -> T) -> T? { buffer.withBytes(body) }
  fileprivate func close() { buffer.close() }
}

/// A viewing handle has no spending authority. Its protected-read owner keeps
/// exact cleanup responsibility until the native camera/review owner takes it.
enum IOSVaultReadResult {
  case created
  case inventory(IOSVaultInventoryObservation)
  case display(IOSVaultDisplayBuffer)
  case address(IOSAddressVerificationResult)
  case phrase(IOSPhraseWords)
  case signingRoundReview(IOSSigningRoundReview)
  case signingRoundResponse(IOSNativeHandle<VaultRoundResponseHandle>)
  case viewingPrepared(IOSViewingInstallOwner, IOSVaultInventoryObservation)
  case creationViewingPrepared(IOSViewingInstallOwner)
  case passphrasePrepared(IOSPassphraseContextOwner)
  case passphraseOpened

  func closePresentation(_: IOSVaultCoordinator.StoreAccess) {
    if case .display(let buffer) = self { buffer.close() }
    if case .address(let result) = self { result.close() }
    if case .phrase(let words) = self { words.close() }
    if case .signingRoundReview(let review) = self { review.close() }
    if case .signingRoundResponse(let response) = self { response.close() }
    if case .viewingPrepared(let owner, _) = self { owner.cancel() }
    if case .creationViewingPrepared(let owner) = self { owner.cancel() }
    if case .passphrasePrepared(let owner) = self { _ = owner.cancel() }
  }
}

enum IOSMonotonicClock {
  static func now() -> TimeInterval { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }
  /// Sleep-inclusive on Darwin, unlike CLOCK_UPTIME_RAW.
  static func milliseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000_000 }
}

enum IOSNativeOwner {
  static func reset() -> Bool {
    let input = Array(#"{"op":"reset"}"#.utf8)
    let output = input.withUnsafeBufferPointer { vault_mobile_call($0.baseAddress, $0.count) }
    defer { vault_mobile_free(output) }
    guard let pointer = output.data, output.len > 0, output.len <= 128,
          let object = try? JSONSerialization.jsonObject(with: Data(bytes: pointer, count: output.len)),
          let dictionary = object as? [String: Any], dictionary.count == 1 else { return false }
    return dictionary["ok"] as? Bool == true
  }
}

enum IOSAccountExportKind: UInt32 {
  case account = 1
  case receiveAddress = 2
  case pqReceiveAddress = 3
}

/// Owns one selected-context export lease from consent until the rendered QR
/// is retired. Cancellation during a native finish suppresses publication;
/// the serial worker performs the final close after that finish returns.
final class IOSAccountExportOwner {
  private enum Phase: Equatable { case owned, finishing, consumed, closing, closed }
  private let lock = NSLock()
  private let cancelNative: (VaultNativeToken) -> UInt32
  let id: String
  let kind: IOSAccountExportKind
  let deadline: TimeInterval
  private var token: VaultNativeToken
  private var phase = Phase.owned
  private var cancelRequested = false
  private var releaseVerified = true

  init(_: IOSVaultCoordinator.StoreAccess, id: String, kind: IOSAccountExportKind, deadline: TimeInterval,
       token: inout VaultNativeToken, cancel: @escaping (VaultNativeToken) -> UInt32) {
    self.id = id
    self.kind = kind
    self.deadline = deadline
    self.token = token
    cancelNative = cancel
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
  }

  /// Returns the native result and whether the exact owner still permits it
  /// to be rendered. The borrowed token is erased before returning.
  func finish<T>(_ body: (VaultNativeToken) -> T) -> (result: T, publish: Bool)? {
    lock.lock()
    guard phase == .owned, !cancelRequested else { lock.unlock(); return nil }
    phase = .finishing
    var borrowed = token
    lock.unlock()
    let result = body(borrowed)
    withUnsafeMutableBytes(of: &borrowed) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.lock()
    let publish = phase == .finishing && !cancelRequested
    phase = .consumed
    withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
    lock.unlock()
    return (result, publish)
  }

  func authorizationLease() -> Data? {
    lock.lock(); defer { lock.unlock() }
    guard kind == .account, phase == .owned, !cancelRequested else { return nil }
    return IOSWalletBytes.tokenData(token)
  }

  var permitsAuthorization: Bool {
    lock.lock(); defer { lock.unlock() }
    return phase == .owned && !cancelRequested
  }

  /// Requests cancellation without racing a finish that already owns the C
  /// call. In that case the worker waits for finish, suppresses its output and
  /// acknowledges cleanup only afterwards.
  func requestCancellation() -> Bool {
    lock.lock()
    switch phase {
    case .owned:
      cancelRequested = true
      phase = .closing
      var owned = token
      withUnsafeMutableBytes(of: &token) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      lock.unlock()
      defer { withUnsafeMutableBytes(of: &owned) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
      let released = [UInt32(0), 5, 6].contains(cancelNative(owned))
      lock.lock(); releaseVerified = released; phase = .closed; lock.unlock()
      return released
    case .finishing:
      cancelRequested = true
      lock.unlock()
      return true
    case .closing:
      lock.unlock()
      return false
    case .consumed, .closed:
      let released = releaseVerified
      lock.unlock()
      return released
    }
  }

  func close() -> Bool {
    lock.lock()
    let finishing = phase == .finishing
    lock.unlock()
    if finishing { return false }
    return requestCancellation()
  }

  deinit { _ = requestCancellation() }
}

enum IOSVaultReadIntent {
  case signingRoundReview(IOSNativeHandle<VaultNativeToken>)
  case signingRoundFinish(IOSSigningRoundLeaseOwner)
  case addressVerify(IOSAddressVerificationInput)
  case phrase(IOSPhraseOwner)
  case viewingInstall(IOSViewingInstallOwner)
  case networkEntry(IOSNativeHandle<VaultNativeToken>)
  case passphrase(IOSPassphraseContextOwner)
  /// Bound to the reveal id. Rust keeps no lease for this read, only its one-use
  /// reveal grant, which the reveal call, Lock or the next read ends.
  /// The account QR with Quantum storage keys, bound to the reveal id like the address.
  case pqAccountQr(IOSNativeHandle<VaultNativeToken>)

  func closeHandle(_: IOSVaultCoordinator.StoreAccess) {
    switch self {
    case .networkEntry(let handle), .signingRoundReview(let handle),
         .pqAccountQr(let handle):
      handle.close()
    default: break
    }
  }
}

final class IOSVaultStore {
  private let sessions: IOSVaultNativeSessions
  let multiWallet: IOSMultiWalletStore

  static func directSessions(_: IOSVaultCoordinator.StoreAccess) -> IOSVaultNativeSessions {
    IOSDirectVaultSessions()
  }

  init(_: IOSVaultCoordinator.StoreAccess) {
    sessions = IOSDirectVaultSessions()
    multiWallet = IOSMultiWalletStore()
  }

  #if DEBUG
  private var fixtureKeychain: IOSVaultKeychain?
  private var fixtureExpectations: IOSVaultExpectations?
  private let network: IOSVaultNetwork = .mainnet

  init(
    _: IOSVaultCoordinator.StoreAccess,
    testKeychain: IOSVaultKeychain,
    sessions: IOSVaultNativeSessions,
    expectations: IOSVaultExpectations,
    testMultiWallet: IOSMultiWalletStore? = nil
  ) {
    fixtureKeychain = testKeychain
    fixtureExpectations = expectations
    self.sessions = sessions
    multiWallet = testMultiWallet ?? IOSMultiWalletStore(
      roots: IOSWalletRootStore(keychain: testKeychain))
  }

  func removeConfirmed() -> Result<Void, IOSVaultFailure> {
    guard let keychain = fixtureKeychain, let expectations = fixtureExpectations else {
      return .failure(.storage)
    }
    return IOSVaultRemoval.perform(keychain: keychain, expectations: expectations, network: network)
  }

  /// Resumes only a creation transaction proven by the exact durable journal.
  /// Keychain presence may be interaction-required here; normal inventory still
  /// performs its fresh metadata inspection before custody can be used.
  func reconcilePendingCreation() throws {
    guard let keychain = fixtureKeychain, let expectations = fixtureExpectations else {
      throw IOSVaultFailure.storage
    }
    try IOSVaultStorage.withLock {
      guard let pending = try expectations.recoverCreationJournal() else { return }
      guard pending.network == network else { throw IOSVaultFailure.storage }
      let form = try expectations.readForm()
      let identities = try IOSVaultQueries.presentIdentities(keychain, network: network)
      let expected = IOSVaultIdentity.bound
      switch pending.state {
      case .prepared:
        guard form == nil, identities.isEmpty else { throw IOSVaultFailure.storage }
        try expectations.deleteCreation(pending)
      case .authorized:
        switch (form, identities) {
        case (nil, let present) where present.isEmpty:
          try expectations.deleteCreation(pending)
        case (nil, let present) where present == [expected]:
          try expectations.commitNew()
          guard try expectations.readForm() == .bound(network) else {
            throw IOSVaultFailure.storage
          }
          try expectations.deleteCreation(pending)
        case (.some(let currentForm), let present)
          where currentForm == .bound(network) && present == [expected]:
          try expectations.deleteCreation(pending)
        default: throw IOSVaultFailure.storage
        }
      }
    }
  }

  // Called inside the foreground commit gate. This context cannot present UI.
  func addConfirmed(_ buffer: IOSNativeVaultBuffer, viewing: IOSViewingInstallOwner) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    IOSVaultStorage.withLock { addConfirmedLocked(buffer, viewing: viewing) }
  }

  private func addConfirmedLocked(_ buffer: IOSNativeVaultBuffer, viewing: IOSViewingInstallOwner) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    guard let keychain = fixtureKeychain, let expectations = fixtureExpectations else {
      return .failure(.storage)
    }
    // Any canonical marker, pending creation or fixed Keychain identity is
    // occupied; creation never replaces an existing custody record.
    do {
      guard try expectations.readForm() == nil,
            try expectations.recoverCreationJournal() == nil,
            try IOSVaultQueries.presentIdentities(keychain, network: network).isEmpty
      else { return .failure(.alreadyExists) }
    } catch let failure as IOSVaultFailure { return .failure(failure) }
    catch { return .failure(.unavailable) }
    guard buffer.status == 0 else {
      switch buffer.status {
      case 1: return .failure(.invalidInput)
      case 3, 6: return .failure(.bindingMismatch)
      case 5: return .failure(.expired)
      case 24: return .failure(.backupMismatch)
      case 25: return .failure(.backupExhausted)
      default: return .failure(.native)
      }
    }
    return autoreleasepool {
      buffer.withBytes { bytes -> Result<IOSVaultReadResult, IOSVaultFailure> in
        guard bytes.count == IOSVaultQueries.payloadBytes,
              vault_custody_validate(bytes.baseAddress, bytes.count) == 0,
              sessions.networkStatus(bytes) == 0,
              let value = CFDataCreateWithBytesNoCopy(
                nil, bytes.baseAddress, bytes.count, kCFAllocatorNull
              ) else { return .failure(.corrupt) }
        let context = LAContext()
        context.interactionNotAllowed = true
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        // Fresh custody always uses the identity bound to this namespace network.
        guard let query = IOSVaultQueries.addition(value, context: context, identity: .bound) else {
          return .failure(.unavailable)
        }
        let viewingPreparedStatus = viewing.withToken {
          sessions.viewingInstallPrepare(
            $0, UnsafeBufferPointer(start: bytes.baseAddress, count: bytes.count))
        }
        guard viewingPreparedStatus == 0 else { return .failure(.storage) }
        let creationPrepared: IOSVaultPendingCreation
        let authorized: IOSVaultPendingCreation
        do {
          creationPrepared = try expectations.prepareCreation(network)
          authorized = try expectations.authorizeCreation(creationPrepared)
        } catch { return .failure(.storage) }
        let status = keychain.add(query)
        guard status == errSecSuccess else { return .failure(.keychain(status)) }
        do { try expectations.commitNew() }
        catch { return .failure(.storage) }
        do { try expectations.deleteCreation(authorized) }
        catch { return .failure(.storage) }
        return .success(.creationViewingPrepared(viewing))
      } ?? .failure(.native)
    }
  }

  #endif

  // The caller owns cancellation and the exact operation lifetime.
  // Never call the Keychain read under a gate lock.
  func useProtected(
    intent: IOSVaultReadIntent,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: @escaping () -> Bool,
    now: @escaping () -> TimeInterval,
    diagnostics: IOSPhraseDiagnosticTrace? = nil,
    authorizationIntent: Data = Data(),
    authorizationGrant: Data = Data()
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    func failed(_ failure: IOSVaultFailure, reason: String? = nil)
      -> Result<IOSVaultReadResult, IOSVaultFailure> {
      diagnostics?.fail(reason ?? failure.diagnosticReason)
      return .failure(failure)
    }
    diagnostics?.mark("protected-precheck")
    guard isCurrent() else { return failed(.cancelled) }
    switch intent {
    case .signingRoundReview, .addressVerify:
      // Review and address facts use the process viewing context and can never
      // fall through to a protected custody read.
      return failed(.native)
    default: break
    }
    let phrase: Bool
    if case .phrase = intent { phrase = true } else { phrase = false }
    return autoreleasepool {
      guard isCurrent() else { return failed(.cancelled) }
      diagnostics?.mark("protected-read")
      do {
        let readIntent: Data
        if case .networkEntry(let owner) = intent {
          guard let data = owner.withValue({ IOSWalletBytes.tokenData($0) }) else { return failed(.cancelled) }
          readIntent = data
        } else if case .passphrase(let owner) = intent {
          guard let token = owner.withSubmittedToken({ IOSWalletBytes.tokenData($0) }) else { return failed(.cancelled) }
          readIntent = token
        } else {
          readIntent = Data()
        }
        return try multiWallet.withSelectedPayload(
          current: isCurrent, readIntent: readIntent,
          authorizationIntent: authorizationIntent,
          authorizationGrant: authorizationGrant
        ) { payload in
          diagnostics?.mark("protected-postcheck")
          diagnostics?.mark("protected-payload")
          guard payload.count == IOSVaultQueries.payloadBytes,
                let pointer = payload.baseAddress else { return failed(.custodyCorrupt) }
          // Only the ephemeral selected-wallet payload enters the existing seed
          // validator. The protected multi-wallet root never reaches it.
          if case .signingRoundFinish = intent { diagnostics?.mark("signing-custody-validate") }
          let custodyStatus = vault_custody_validate(pointer, IOSVaultQueries.payloadBytes)
          switch custodyStatus {
          case 0: break
          case 1:
            diagnostics?.fail("corrupt", nativeStatus: custodyStatus)
            return failed(.custodyCorrupt)
          default:
            diagnostics?.fail("native", nativeStatus: custodyStatus)
            return failed(.native)
          }
      // The complete canonical Mainnet custody record passed. Phrase viewing
      // needs no derived account; other purposes use native-selected derivation.
      let targetEntry: Bool
      if case .networkEntry = intent { targetEntry = true } else { targetEntry = false }
      if !phrase && !targetEntry {
        if case .signingRoundFinish = intent { diagnostics?.mark("signing-network-status") }
        let networkStatus = sessions.networkStatus(
          UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        switch networkStatus {
        case 0: break
        case 11:
          diagnostics?.fail("network-mismatch", nativeStatus: networkStatus)
          return failed(.networkMismatch)

        case 1:
          diagnostics?.fail("corrupt", nativeStatus: networkStatus)
          return failed(.custodyCorrupt)
        default:
          diagnostics?.fail("native", nativeStatus: networkStatus)
          return failed(.native)
        }
      }
      guard isCurrent() else { return failed(.cancelled) }
      if case .networkEntry(let owner) = intent {
        guard admission.isCurrent(admissionTicket),
              let status = owner.withValue({ vault_network_switch_prepare($0, pointer, IOSVaultQueries.payloadBytes) })
        else { return failed(.cancelled) }
        guard isCurrent(), admission.isCurrent(admissionTicket) else { return failed(.cancelled) }
        if let failure = IOSVaultReadStatus.networkEntry(status) { return failed(failure) }
        return .success(.inventory(IOSVaultInventoryObservation(.locked, recoveryEligible: true)))
      }
      if case .viewingInstall(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else { return failed(.cancelled) }
        diagnostics?.mark("viewing-derive")
        let status = owner.withToken {
          sessions.viewingInstallPrepare(
            $0, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else { return failed(.cancelled) }
        if let failure = IOSVaultReadStatus.viewingInstall(status) { return failed(failure) }
        return .success(.viewingPrepared(
          owner, IOSVaultInventoryObservation(.locked, recoveryEligible: true)))
      }
      if case .passphrase(let owner) = intent {
        guard admission.isCurrent(admissionTicket), isCurrent() else {
          return .failure(.cancelled)
        }
        let status = owner.prepare {
          sessions.preparePassphraseContext(
            $0, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes))
        }
        guard admission.isCurrent(admissionTicket), isCurrent() else {
          return .failure(.cancelled)
        }
        if let failure = IOSVaultReadStatus.passphrase(status) { return .failure(failure) }
        return .success(.passphrasePrepared(owner))
      }
      if case .signingRoundFinish(let owner) = intent {
        guard admission.isCurrent(admissionTicket) else {
          diagnostics?.mark("signing-admission")
          diagnostics?.fail("cancelled")
          return .failure(.cancelled)
        }
        let finished: Result<IOSVaultReadResult, IOSVaultFailure>? = owner.withToken { lease in
          let protected = UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)
          diagnostics?.mark("signing-round-finish")
          var native = sessions.finishRound(lease, protected)
          defer { withUnsafeMutableBytes(of: &native) { IOSSharedSpendBytes.erase($0) } }
          guard native.status == 0 else {
            let failure = IOSVaultReadStatus.signingFailure(native.status)
            diagnostics?.fail(failure.diagnosticReason, nativeStatus: native.status)
            return .failure(failure)
          }
          diagnostics?.mark("signing-response-handle")
          guard IOSSigningRoundCoordinator.validResponse(native.response) else {
            diagnostics?.fail("native", nativeStatus: 0)
            return .failure(.native)
          }
          diagnostics?.mark("signing-admission")
          guard isCurrent(), admission.isCurrent(admissionTicket) else {
            diagnostics?.fail("native", nativeStatus: native.status)
            return .failure(.native)
          }
          owner.close()
          return .success(.signingRoundResponse(IOSNativeHandle(native.response)))
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          diagnostics?.mark("signing-admission")
          diagnostics?.fail("cancelled")
          return .failure(.cancelled)
        }
        return finished ?? .failure(.cancelled)
      }
      let seedDisplay: ((UnsafeBufferPointer<UInt8>) -> VaultNativeFinishResult)?
      switch intent {
      case .pqAccountQr: seedDisplay = sessions.pqAccountQr
      default: seedDisplay = nil
      }
      if let seedDisplay {
        guard admission.isCurrent(admissionTicket), isCurrent() else { return failed(.cancelled) }
        // Rust reads the borrowed record only during this call, which uses up the
        // grant its read left; the selected payload owner erases it when this
        // closure returns.
        let display = IOSNativeVaultBuffer(seedDisplay(
          UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes)))
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          display.close(); return failed(.cancelled)
        }
        guard display.status == 0 else {
          guard display.isEmptyAllocation else { display.close(); return failed(.native) }
          return failed(IOSVaultReadStatus.accountDisplayFailure(display.status))
        }
        return display.publicResult(maximumBytes: 96 * 1024)
      }
      switch intent {
      case .phrase(let owner):
        guard admission.isCurrent(admissionTicket), isCurrent() else { return failed(.cancelled) }
        diagnostics?.mark("phrase-derive")
        let revealed = owner.withHandle { token in
          IOSPhraseWords.reveal(deadline: owner.deadline, now: now) { output in
            sessions.revealPhrase(token, UnsafeBufferPointer(start: pointer, count: IOSVaultQueries.payloadBytes), output)
          }
        }
        guard isCurrent(), admission.isCurrent(admissionTicket) else {
          if case .success(let words)? = revealed { words.close() }
          return failed(.cancelled)
        }
        guard let revealed else { return failed(.cancelled) }
        if case .failure(let failure) = revealed { diagnostics?.fail(failure.diagnosticReason) }
        return revealed.map { .phrase($0) }
      case .addressVerify, .signingRoundReview, .signingRoundFinish,
           .viewingInstall, .networkEntry, .passphrase, .pqAccountQr:
        return .failure(.native)
      }
        }
      } catch let failure as IOSVaultFailure {
        return failed(failure.custodyReadFailure)
      } catch {
        return failed(.storage)
      }
    }
  }

  func reviewSigningRound(
    token: VaultNativeToken,
    admission: IOSRustAdmission,
    admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool,
    prepared: IOSPreparedRoundSnapshot? = nil
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    IOSVaultViewingReads.reviewSigningRound(
      sessions: sessions, token: token, admission: admission, admissionTicket: admissionTicket,
      isCurrent: isCurrent, prepared: prepared
    ).map { .signingRoundReview($0) }
  }

  func verifyAddress(
    input: IOSAddressVerificationInput,
    admission: IOSRustAdmission, admissionTicket: IOSRustAdmission.Ticket,
    isCurrent: () -> Bool
  ) -> Result<IOSVaultReadResult, IOSVaultFailure> {
    IOSVaultViewingReads.verifyAddress(
      input: input, admission: admission, admissionTicket: admissionTicket, isCurrent: isCurrent
    ).map { .address($0) }
  }
}

final class IOSVaultAnswers {
  private let lock = NSLock()
  private let restored: Bool
  private var live = true

  private init(restored: Void) {
    self.restored = true
  }

  static func createdDraft() -> IOSVaultAnswers {
    IOSVaultAnswers(UnsafeRawBufferPointer(start: nil, count: 0))!
  }

  static func restoredDraft() -> IOSVaultAnswers {
    IOSVaultAnswers(restored: ())
  }

  var additionMetadata: Data {
    lock.lock()
    defer { lock.unlock() }
    let origin: UInt8 = restored ? 2 : 1
    return (try? IOSWalletAdditionMetadata(
      origin: origin,
      setupMonth: IOSVaultSetupMonth.local()).bytes) ?? Data()
  }

  init?(_ source: UnsafeRawBufferPointer) {
    guard source.isEmpty else { return nil }
    restored = false
  }

  func confirm(_ token: VaultNativeToken) -> IOSNativeVaultBuffer {
    lock.lock()
    defer { live = false; lock.unlock() }
    guard live else {
      return IOSNativeVaultBuffer(VaultNativeFinishResult(
        status: 3, response: VaultMobileBuffer(data: nil, len: 0)))
    }
    return IOSNativeVaultBuffer(restored
      ? vault_custody_complete_restore(token)
      : vault_custody_complete_creation(token))
  }

  func withDraftAnswers<T>(
    _ body: (UnsafeBufferPointer<UInt8>) throws -> T
  ) throws -> T {
    lock.lock()
    defer { lock.unlock() }
    guard live else { throw IOSVaultFailure.bindingMismatch }
    return try body(UnsafeBufferPointer(start: nil, count: 0))
  }

  func erase() {
    lock.lock()
    live = false
    lock.unlock()
  }
}

private struct IOSDirectVaultSessions: IOSVaultNativeSessions {
  func beginPhrase() -> VaultPhraseBeginResult { vault_phrase_reveal_begin() }
  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    vault_custody_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func abortDraft(_ token: VaultNativeToken) -> UInt32 { vault_custody_abort(token) }
  func cancelHandle(_ handle: VaultNativeToken) -> UInt32 { vault_native_cancel_handle(handle) }
  func reset() -> Bool { IOSNativeOwner.reset() }
}
