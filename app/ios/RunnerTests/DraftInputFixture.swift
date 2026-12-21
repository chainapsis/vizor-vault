import Darwin
@testable import Runner
import Foundation
import Security
import UIKit

/// Secret/session ownership only. Flutter owns setup presentation and input.
final class IOSDraftInputFixture {
  private let workEffects: IOSPrivateWorkEffects
  private let mode: IOSRecoverySession.Mode
  private let rustOwnsDraft: Bool
  private let native: IOSRecoveryNative
  private let committer: IOSRecoveryCommitter
  private let cleanupFailure: () -> Void
  private let safe: () -> Bool
  private let screenshotShielded: () -> Bool
  private let idle: IOSIdlePreferenceController
  private let wakeOwner = "recovery:\(UUID().uuidString)"
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var session: IOSRecoverySession?
  private var submission: IOSRecoverySubmission?
  private(set) var closed = false
  private var started = false
  private var readyForRecovery = false
  private var publicDetached = false
  private var setupWordsRevealed = false
  private var commitBusy = false
  private var transition: ((IOSSetupBackupPhase) -> Void)?
  private var saveAccepted: (() -> Void)?
  private var quizExposed: () -> Bool = { false }
  private var inputOperation: String?
  private var inputToken: IOSWalletBytes?
  private var inputWork: IOSPrivateWorkRegistration?
  private var observers: [NSObjectProtocol] = []

  init(workEffects: IOSPrivateWorkEffects, mode: IOSRecoverySession.Mode, rustOwnsDraft: Bool = false, native: IOSRecoveryNative,
       committer: IOSRecoveryCommitter, screenshotShielded: @escaping () -> Bool = { false },
       safe: @escaping () -> Bool,
       cleanupFailure: @escaping () -> Void, idle: IOSIdlePreferenceController = .shared,
       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.mode = mode; self.rustOwnsDraft = rustOwnsDraft; self.native = native; self.committer = committer
    self.workEffects = workEffects
    self.safe = safe; self.screenshotShielded = screenshotShielded; self.cleanupFailure = cleanupFailure
    self.idle = idle; self.completion = completion
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.userDidTakeScreenshotNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // A confirmed shield keeps restore input and the quiz; the scene informs.
      guard let self, !self.closed, !self.screenshotShielded() else { return }
      if self.restoreInputActive { self.finish(.failure(.screenshotTaken)) }
      else if self.quizExposed() { self.finish(.failure(.recoveryScreenshotExposure)) }
    })
  }
  deinit { observers.forEach(NotificationCenter.default.removeObserver) }

  var isCurrent: Bool { !closed }
  #if DEBUG
  var testHasRecoverySession: Bool { session != nil }
  var testPublicBackupDetached: Bool { publicDetached }
  var testSessionPhase: IOSRecoverySession.Phase? { session?.phase }
  #endif
  var restoreInputActive: Bool {
    !closed && publicDetached && mode == .restore && session?.phase == .entering
  }

  func configurePublicBackup(accepted: @escaping () -> Void,
      quizExposed: @escaping () -> Bool = { false },
      transition: @escaping (IOSSetupBackupPhase) -> Void) {
    precondition(Thread.isMainThread && !started)
    self.saveAccepted = accepted; self.quizExposed = quizExposed; self.transition = transition
  }

  func start() throws {
    precondition(Thread.isMainThread)
    guard !closed, safe(), transition != nil else { throw IOSVaultFailure.inactive }
    if started {
      guard publicDetached else { throw IOSVaultFailure.inactive }
      try resumeCredentialAdvance()
      return
    }
    started = true
    committer.beginSetup { [weak self] result in
      guard let self, !self.closed else { return }
      switch result {
      case .success:
        self.readyForRecovery = true
        self.resume()
      case .failure(let error): self.finish(.failure(error))
      }
    }
  }

  /// An OS authentication callback can precede foreground activation. Its
  /// admitted authorization remains native until the existing scene resumes.
  func resume() {
    guard !closed, safe() else { return }
    if restoreInputActive {
      idle.beginSecret(owner: wakeOwner)
      return
    }
    guard readyForRecovery else { return }
    readyForRecovery = false
    do {
      let session = try IOSRecoverySession(mode: mode, rustOwnsDraft: rustOwnsDraft, native: native, cleanupFailure: cleanupFailure)
      self.session = session
      submission = IOSRecoverySubmission(session: session, committer: committer)
      publicDetached = true
      if mode == .restore { idle.beginSecret(owner: wakeOwner) }
      transition?(mode == .restore ? .restoreInput : .backupIntroduction)
    } catch { finish(.failure((error as? IOSVaultFailure) ?? .native)) }
  }

  func returnCredentialChildToChoice() -> Bool { committer.returnToSetupChoice() }
  func rewindCredentialConfirmation() -> Bool { committer.rewindCredentialConfirmation() }
  func resumeCredentialAdvance() throws {
    guard !closed, started, session == nil, safe() else { throw IOSVaultFailure.inactive }
    publicDetached = false
    try committer.resumeSetupCredential()
  }
  func returnToSetupChoice(completion: @escaping () -> Void) {
    guard !closed, started, session == nil, safe() else { finish(.failure(.unavailable)); return }
    publicDetached = true
    completion()
  }

  func beginInput(_ operation: String) throws -> IOSWalletBytes {
    guard restoreInputActive, safe() else { throw IOSVaultFailure.inactive }
    guard inputOperation == nil, inputToken == nil else { throw IOSVaultFailure.busy }
    guard let work = workEffects.begin(VAULT_WORK_SETUP, retire: { [weak self] _ in self?.interrupt() }) else {
      throw IOSVaultFailure.busy
    }
    guard work.phase(VAULT_WORK_PHASE_RETAINED) else {
      _ = work.end(confirmed: true)
      throw IOSVaultFailure.cancelled
    }
    let token = IOSWalletBytes(count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, token.count, token.pointer) == errSecSuccess else {
      token.erase()
      guard work.end(confirmed: true) else { cleanupFailure(); throw IOSVaultFailure.storage }
      throw IOSVaultFailure.unavailable
    }
    inputOperation = operation; inputToken = token; inputWork = work
    let copy = IOSWalletBytes(count: 32)
    copy.pointer.update(from: token.pointer, count: token.count)
    return copy
  }

  /// Consume the capability before checksum work; no packet borrow escapes.
  func submitInput(_ operation: String, token: UnsafeBufferPointer<UInt8>,
                   indices: UnsafeBufferPointer<UInt8>) throws -> Bool {
    guard restoreInputActive, safe(), inputWork?.live == true, inputOperation == operation,
          let owned = inputToken, token.count == owned.count, let session else {
      throw IOSVaultFailure.cancelled
    }
    var difference: UInt8 = 0
    for index in 0..<owned.count { difference |= token[index] ^ owned.pointer[index] }
    guard difference == 0 else { throw IOSVaultFailure.cancelled }
    let work = inputWork; inputWork = nil
    clearInput()
    let accepted: Bool
    do {
      do {
        try session.adoptRestoreIndices(indices)
        try submitRecovery()
        accepted = true
      } catch IOSVaultFailure.corrupt where session.readyForConfirmation {
        try session.restartRestore()
        accepted = false
      }
    } catch {
      if work?.end(confirmed: true) == false { cleanupFailure(); throw IOSVaultFailure.storage }
      throw error
    }
    if work?.end(confirmed: true) == false { cleanupFailure(); throw IOSVaultFailure.storage }
    return accepted
  }
  func cancelInput(_ operation: String) throws -> Bool {
    guard inputOperation == operation else { return false }
    let work = inputWork; inputWork = nil
    clearInput()
    if work?.end(confirmed: true) == false { cleanupFailure(); throw IOSVaultFailure.storage }
    return true
  }
  private func clearInput() {
    inputOperation = nil; inputToken?.erase(); inputToken = nil
  }

  func suspendRestoreWakeHold() {
    if mode == .restore { idle.endSecret(owner: wakeOwner) }
  }
  func suspendDisplay() {
    suspendRestoreWakeHold()
    session?.discardDisplayWords()
    session?.discardDisplayChoices()
  }
  private func submitRecovery() throws {
    guard !closed, !commitBusy, let submission else { throw IOSVaultFailure.cancelled }
    commitBusy = true
    idle.endSecret(owner: wakeOwner)
    try submission.submit(accepted: { [weak self] in
      guard let self, self.mode == .create else { return }
      self.saveAccepted?()
    }) { [weak self] in self?.finish($0) }
    if !closed, mode == .create, submission.ownsAcceptedWork {
      transition?(.saving)
    }
  }
  func close() {
    finish(.failure(session?.phase == .confirmationExhausted ? .backupExhausted : .cancelled))
  }
  func interrupt() {
    finish(.failure(session != nil && session?.phase != .committing ? .recoveryInterrupted : .inactive))
  }
  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    guard !closed else { return }
    closed = true; readyForRecovery = false
    let work = inputWork; inputWork = nil
    clearInput(); idle.endSecret(owner: wakeOwner)
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    let complete: (Result<Void, IOSVaultFailure>) -> Void = { cleanup in
      let workClean = work?.end(confirmed: (try? cleanup.get()) != nil) != false
      let published = self.submission?.completedPublication == true
      self.session = nil; self.submission = nil
      let actual: Result<Void, IOSVaultFailure>
      if case .success = cleanup, workClean { actual = published ? .success(()) : result }
      else { self.cleanupFailure(); actual = .failure(.storage) }
      let callback = self.completion; self.completion = nil
      callback?(actual)
    }
    if let submission { submission.cancel(completion: complete) }
    else {
      committer.cancelSetup { cleanup in
        let erased = self.session?.close() ?? .success(())
        if case .success = erased { complete(cleanup) } else { complete(.failure(.storage)) }
      }
    }
  }
}

private final class IOSRecoveryBytes {
  let pointer: UnsafeMutablePointer<UInt8>
  let count: Int

  init(_ count: Int) {
    self.count = count
    pointer = .allocate(capacity: count)
    pointer.initialize(repeating: 0, count: count)
  }

  deinit { erase(); pointer.deallocate() }
  func erase() { _ = memset_s(pointer, count, 0, count) }
  subscript(_ index: Int) -> UInt8 {
    get { precondition((0..<count).contains(index)); return pointer[index] }
    set { precondition((0..<count).contains(index)); pointer[index] = newValue }
  }
  func index(at position: Int) -> Int { Int(self[position * 2]) * 256 + Int(self[position * 2 + 1]) }
  func setIndex(_ value: Int, at position: Int) {
    self[position * 2] = UInt8(value >> 8)
    self[position * 2 + 1] = UInt8(value & 255)
  }
  func borrow<T>(_ body: (UnsafeRawBufferPointer) throws -> T) rethrows -> T {
    try body(UnsafeRawBufferPointer(start: pointer, count: count))
  }
}

/// Owns native-only bounded secret indices and input. The word-display packet
/// builder resolves one public dictionary entry at a time; there is no
/// complete-phrase getter.
final class IOSRecoverySession {
  enum Mode { case create, restore }
  enum Phase {
    case entering
    case revealing, confirming, backupConfirmed, confirmationExhausted, readyToProtect
    case committing, closed
  }
  let dictionary: [String]
  private(set) var phase: Phase
  private(set) var selectedCount = 0

  private let mode: Mode
  private let rustOwnsDraft: Bool
  private let native: IOSRecoveryNative
  private let cleanupFailure: () -> Void
  private let indices = IOSRecoveryBytes(48)
  private let quizOptions = IOSRecoveryBytes(10)
  private(set) var quizGeneration: UInt64 = 0
  private(set) var quizIndex: Int?
  private(set) var quizTriesLeft: Int = 3
  private(set) var quizWrong = false
  private var quizComplete = false
  private var token: VaultNativeToken?
  private var terminalFailure: IOSVaultFailure?

  init(mode: Mode, rustOwnsDraft: Bool = false, native: IOSRecoveryNative = IOSDirectRecoveryNative(),
       now _: @escaping () -> TimeInterval = IOSMonotonicClock.now,
       cleanupFailure: @escaping () -> Void = {}) throws {
    self.mode = mode
    self.rustOwnsDraft = rustOwnsDraft
    self.native = native
    self.cleanupFailure = cleanupFailure
    switch mode {
    case .create: phase = .revealing
    case .restore: phase = .entering
    }
    dictionary = try IOSRecoveryDictionary.load(native.dictionary())
    if mode == .create && !rustOwnsDraft {
      do {
        var result = native.create()
        try takeDraft(&result)
        try readWords()
      }
      catch { let cleanup = close(); throw cleanup.failure ?? error }
    }
  }

  deinit { _ = close() }

  #if DEBUG
  var testIndicesErased: Bool { (0..<indices.count).allSatisfy { indices[$0] == 0 } }
  #endif

  func requireLive() throws {
    guard phase != .closed else { throw IOSVaultFailure.cancelled }
  }

  func wordIndex(at position: Int) throws -> Int? {
    try requireLive()
    guard (phase == .entering || phase == .revealing),
          (0..<selectedCount).contains(position) else { return nil }
    return indices.index(at: position)
  }

  var readyForConfirmation: Bool {
    phase == .entering && selectedCount == 24
  }

  func restartRestore() throws {
    guard readyForConfirmation, token == nil else { throw IOSVaultFailure.cancelled }
    indices.erase()
    selectedCount = 0
  }

  private func beginConfirmation() throws {
    try requireLive()
    guard mode == .restore, readyForConfirmation else { throw IOSVaultFailure.corrupt }
    var result = indices.borrow { native.restore($0) }
    try takeDraft(&result)
    phase = .readyToProtect
  }

  /// One synchronous channel borrow; Rust remains the checksum authority.
  func adoptRestoreIndices(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    try requireLive()
    guard mode == .restore, phase == .entering, selectedCount == 0, token == nil,
          bytes.count == 48 else { throw IOSVaultFailure.invalidInput }
    for index in 0..<48 { indices[index] = bytes[index] }
    selectedCount = 24
    do {
      try beginConfirmation()
    } catch IOSVaultFailure.corrupt {
      // Only a checksum rejection stays ready for the owner's restart;
      // every other failure ends this one-shot submission.
      throw IOSVaultFailure.corrupt
    } catch {
      indices.erase(); selectedCount = 0
      throw error
    }
    indices.erase(); selectedCount = 0
  }

  func beginQuiz() throws {
    try requireLive()
    guard mode == .create, phase == .revealing, let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    do {
      try native.beginQuiz(token) { try acceptQuiz($0) }
      indices.erase()
      selectedCount = 0
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
  }

  /// Retire W's indices before mounting Q. The same Rust draft still owns the
  /// challenge; only its explicit beginQuiz may supply native candidate words.
  func discardDisplayWords() {
    guard mode == .create, phase == .revealing else { return }
    indices.erase(); selectedCount = 0
  }

  func discardDisplayChoices() { quizOptions.erase() }

  func resumeDisplay() throws {
    try requireLive()
    guard mode == .create, let token else { throw IOSVaultFailure.cancelled }
    do {
      switch phase {
      case .revealing: try readWords()
      case .confirming:
        guard quizIndex != nil else { throw IOSVaultFailure.cancelled }
        try native.resumeQuiz(token, generation: quizGeneration) {
          try acceptQuiz($0)
        }
      case .backupConfirmed, .confirmationExhausted: break
      default: throw IOSVaultFailure.cancelled
      }
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
  }

  func quizOptionIndex(_ position: Int) -> Int? {
    guard phase == .confirming, quizIndex != nil, (0..<5).contains(position) else { return nil }
    return quizOptions.index(at: position)
  }

  func chooseQuiz(generation: UInt64, position: Int) throws {
    try requireLive()
    guard phase == .confirming, quizIndex != nil, let token,
          generation == quizGeneration, (0..<5).contains(position) else { return }
    do {
      try native.chooseQuiz(token, generation: generation, option: UInt8(position)) {
        try acceptQuiz($0)
      }
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
  }

  func returnToQuizWords() throws {
    try requireLive()
    guard phase == .confirmationExhausted, let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    do {
      guard native.returnQuiz(token) == 0 else { throw IOSVaultFailure.native }
      try readWords()
    } catch {
      let cleanup = close()
      throw cleanup.failure ?? error
    }
    quizIndex = nil
    quizTriesLeft = 3
    quizOptions.erase()
    quizWrong = false
    phase = .revealing
  }

  /// Rust validated this packet against its own challenge; native only stores it.
  private func acceptQuiz(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    try requireLive()
    guard bytes.count == 22, let base = bytes.baseAddress else { throw IOSVaultFailure.native }
    let outcome = UInt32(bytes[1])
    quizComplete = outcome == VAULT_QUIZ_COMPLETE
    quizWrong = outcome == VAULT_QUIZ_RETRY
    quizTriesLeft = Int(bytes[3])
    quizGeneration = bytes[4..<12].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
    quizOptions.pointer.update(from: base.advanced(by: 12), count: quizOptions.count)
    switch outcome {
    case VAULT_QUIZ_COMPLETE: quizIndex = nil; phase = .backupConfirmed
    case VAULT_QUIZ_EXHAUSTED: quizIndex = nil; phase = .confirmationExhausted
    default: quizIndex = Int(bytes[2]); phase = .confirming
    }
  }

  /// Only a completed creation quiz or validated restore draft can be transferred.
  /// Rejected admission cannot cancel a different signing/export operation.
  func commit(confirmed: (VaultNativeToken, UnsafeRawBufferPointer) -> Bool,
              restored: (VaultNativeToken) -> Bool) throws -> Bool {
    try requireLive()
    let isRestore = phase == .readyToProtect
    guard (isRestore || (phase == .backupConfirmed && quizComplete)), let token else {
      throw IOSVaultFailure.bindingMismatch
    }
    phase = .committing
    let accepted = isRestore
      ? restored(token)
      : confirmed(token, UnsafeRawBufferPointer(start: nil, count: 0))
    // The credential is chosen before recovery entry, so no Back path can
    // reveal the draft after admission. The committer owns the native draft;
    // this session keeps no word indices.
    if accepted {
      eraseToken()
      eraseBuffers()
    }
    else if let failure = close().failure { throw failure }
    return accepted
  }

  @discardableResult
  func close() -> Result<Void, IOSVaultFailure> {
    guard phase != .closed else { return terminalFailure.map { .failure($0) } ?? .success(()) }
    phase = .closed
    var owned = token
    eraseToken()
    defer { if owned != nil { withUnsafeMutableBytes(of: &owned!) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } } }
    var released = true
    if let owned {
      let status = native.abort(owned)
      released = VaultNativeStatusTable.draftReleasedStatuses.contains(status) || native.reset()
    }
    eraseBuffers()
    if !released { return .failure(failCleanup()) }
    return .success(())
  }

  private func eraseToken() {
    if token != nil {
      withUnsafeMutableBytes(of: &token!) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
      token = nil
    }
  }
  private func eraseBuffers() {
    indices.erase()
    quizOptions.erase(); quizGeneration = 0; quizIndex = nil
    quizComplete = false; quizWrong = false; quizTriesLeft = 3
    selectedCount = 0
  }
  private func takeDraft(_ result: inout VaultNativeLeaseResult) throws {
    defer { withUnsafeMutableBytes(of: &result) { IOSSharedSpendBytes.erase($0) } }
    guard result.status == 0 else {
      // Every failed begin leaves this caller without a draft. In particular,
      // Pending belongs to another owner and must never trigger global reset.
      throw VaultNativeStatusTable.recoveryFailure(result.status)
    }
    guard withUnsafeBytes(of: result.lease, { $0.contains { $0 != 0 } }) else {
      if !native.reset() { throw failCleanup() }
      throw IOSVaultFailure.native
    }
    token = result.lease
    try requireLive()
  }
  private func failCleanup() -> IOSVaultFailure {
    let firstFailure = terminalFailure == nil
    terminalFailure = .storage
    phase = .closed
    eraseToken()
    eraseBuffers()
    if firstFailure { cleanupFailure() }
    return .storage
  }
  private func readWords() throws {
    guard let token else { throw IOSVaultFailure.native }
    try Self.withResult(native.words(token), exact: 48) { bytes in
      indices.pointer.update(from: bytes.baseAddress!, count: 48)
    }
    try requireLive()
    selectedCount = 24
  }
  private static func withResult<T>(_ result: VaultNativeFinishResult, exact: Int? = nil,
                                    maximum: Int = 48,
                                    _ body: (UnsafeBufferPointer<UInt8>) throws -> T) throws -> T {
    defer { vault_mobile_free(result.response) }
    guard result.status == 0 else { throw result.status == VaultStatusCode.expired ? IOSVaultFailure.expired : IOSVaultFailure.native }
    guard let pointer = result.response.data, result.response.len > 0, result.response.len <= maximum,
          exact == nil || result.response.len == exact else { throw IOSVaultFailure.native }
    return try body(UnsafeBufferPointer(start: pointer, count: result.response.len))
  }
}

private extension Result where Failure == IOSVaultFailure {
  var failure: IOSVaultFailure? { if case .failure(let failure) = self { return failure }; return nil }
}

/// Records accepted native ownership before any synchronous rejection callback
/// can close the editor. Rejected recovery cannot cancel another vault read.
final class IOSRecoverySubmission {
  private static let workBudget = IOSProtectedAction.setupSeconds
  private let session: IOSRecoverySession
  private let committer: IOSRecoveryCommitter
  private let now: () -> TimeInterval
  private var ownsCustody = false
  private var acceptedWork = false
  private(set) var completedPublication = false
  private var closing = false
  private var delivered = false
  private var closed: Result<Void, IOSVaultFailure>?
  private var closeWaiters: [(Result<Void, IOSVaultFailure>) -> Void] = []

  init(session: IOSRecoverySession, committer: IOSRecoveryCommitter,
       now: @escaping () -> TimeInterval = IOSMonotonicClock.now) {
    self.session = session
    self.committer = committer
    self.now = now
  }

  var ownsAcceptedWork: Bool { ownsCustody && !closing && !delivered }

  func submit(accepted onAcceptedWork: (() -> Void)? = nil,
              completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) throws {
    guard !closing, !delivered, !ownsCustody else { throw IOSVaultFailure.cancelled }
    var admissionKnown = false
    var early: Result<Void, IOSVaultFailure>?
    func deliver(_ result: Result<Void, IOSVaultFailure>) {
      guard !delivered else { return }
      delivered = true
      ownsCustody = false
      if acceptedWork, case .success = result { completedPublication = true }
      // Cancellation still joins the accepted worker. Preserve its actual
      // publication receipt for the closing controller instead of discarding it.
      guard !closing else { return }
      completion(result)
    }
    func callback(_ result: Result<Void, IOSVaultFailure>) {
      if admissionKnown { deliver(result) } else { early = result }
    }
    let workDeadline = now() + Self.workBudget
    let accepted = try session.commit(confirmed: { token, answers in
      committer.protectRecovery(token: token, answers: answers, deadline: workDeadline) { result in
        callback(result)
      }
    }, restored: { token in
      committer.completeRestoredDraft(
        token: token,
        deadline: workDeadline, completion: callback)
    })
    ownsCustody = accepted
    acceptedWork = accepted
    admissionKnown = true
    if accepted { onAcceptedWork?() }
    if let early { deliver(early) }
  }

  func cancel(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    if let closed { completion(closed); return }
    closeWaiters.append(completion)
    guard !closing else { return }
    closing = true
    if ownsCustody {
      ownsCustody = false
      committer.cancelRecovery { self.finishClose($0) }
    } else {
      // Retire the draft first. Setup retirement calls Lock, which may
      // invalidate its token before the native session can abort it.
      session.close()
      committer.cancelSetup { self.finishClose($0) }
    }
  }

  private func finishClose(_ cleanup: Result<Void, IOSVaultFailure>) {
    let erased = session.close()
    let result: Result<Void, IOSVaultFailure>
    if case .success = cleanup, case .success = erased { result = .success(()) }
    else { result = .failure(.storage) }
    closed = result
    let callbacks = closeWaiters
    closeWaiters.removeAll()
    callbacks.forEach { $0(result) }
  }
}

extension IOSMultiWalletStore {
  /// Transfers the exact selected-wallet action into Rust's post-lock setup
  /// permission. A pending reply only polls the switch started by this call;
  /// every other refusal is terminal and cannot begin a replacement intent.
  func beginAdditionTransfer(current: () -> Bool) throws {
    let deadline = try additionFixtureDeadline()
    while true {
      guard current() else { throw IOSVaultFailure.cancelled }
      let reply = try IOSWalletNative.beginAdditionTransfer()
      let outcome = IOSWalletOutcome(rawValue: reply.outcome)
      reply.close()
      guard let outcome else { throw IOSVaultFailure.storage }
      switch outcome {
      case .ok: return
      case .pending where IOSMonotonicClock.now() < deadline:
        Thread.sleep(forTimeInterval: 0.01)
      case .pending:
        throw IOSVaultFailure.storage
      default:
        throw Self.failure(for: outcome)
      }
    }
  }
}
