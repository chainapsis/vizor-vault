import Foundation
import Security
import UIKit

/// Secret/session ownership only. Flutter owns setup presentation and input.
final class IOSRecoveryOwner {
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
    if rustOwnsDraft && mode == .create {
      publicDetached = true
      transition?(.backupIntroduction)
      return
    }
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

  func continuePublicBackup(_ action: IOSSetupBackupAction) throws {
    guard mode == .create, !closed, publicDetached, safe(), let session else {
      throw IOSVaultFailure.invalidInput
    }
    try session.requireLive()
    switch action {
    case .revealWords:
      guard session.phase == .revealing, !setupWordsRevealed else { throw IOSVaultFailure.invalidInput }
      setupWordsRevealed = true
    case .showWordsAgain:
      guard session.phase == .confirmationExhausted else { throw IOSVaultFailure.invalidInput }
      try session.returnToQuizWords(); setupWordsRevealed = true
    case .beginQuiz:
      guard session.phase == .revealing, setupWordsRevealed else { throw IOSVaultFailure.invalidInput }
      try session.beginQuiz(); setupWordsRevealed = false
    case .save:
      guard session.phase == .backupConfirmed else { throw IOSVaultFailure.invalidInput }
      try submitRecovery()
    case .resumeDisplay:
      try session.resumeDisplay()
    }
  }

  func wordDisplayPacket(_ request: IOSWordDisplayRequest) throws -> IOSWordDisplayPacket {
    guard mode == .create, !closed, publicDetached, safe(), setupWordsRevealed,
          let session, session.phase == .revealing else { throw IOSVaultFailure.cancelled }
    return try IOSWordDisplayPacket(request: request, dictionary: session.dictionary,
      index: { try session.wordIndex(at: $0) })
  }
  func retireWordDisplay() { session?.discardDisplayWords() }
  func suspendRestoreWakeHold() {
    if mode == .restore { idle.endSecret(owner: wakeOwner) }
  }
  func suspendDisplay() {
    suspendRestoreWakeHold()
    session?.discardDisplayWords()
    session?.discardDisplayChoices()
  }
  func resumeDisplay() throws -> IOSSetupQuizState? {
    try continuePublicBackup(.resumeDisplay)
    return session?.phase == .revealing ? nil : try quizState()
  }
  func quizState() throws -> IOSSetupQuizState {
    guard mode == .create, !closed, publicDetached, safe(), let session else { throw IOSVaultFailure.cancelled }
    switch session.phase {
    case .confirming:
      guard let index = session.quizIndex else { throw IOSVaultFailure.native }
      return .ready(round: index + 1, triesLeft: session.quizTriesLeft)
    case .backupConfirmed: return .confirmed
    case .confirmationExhausted: return .exhausted
    default: throw IOSVaultFailure.cancelled
    }
  }
  #if DEBUG
  var testQuizDisplayFailure: IOSVaultFailure?
  #endif
  func quizDisplayPacket(_ request: IOSWordDisplayRequest) throws -> IOSWordDisplayPacket {
    guard case .ready(let round, let tries) = try quizState(), request.round == Int64(round),
          let session else { throw IOSVaultFailure.cancelled }
    #if DEBUG
    if let testQuizDisplayFailure { throw testQuizDisplayFailure }
    #endif
    return try IOSWordDisplayPacket(request: request, dictionary: session.dictionary, triesLeft: tries,
      index: { session.quizOptionIndex($0) })
  }
  func chooseQuiz(slot: Int) throws -> (correct: Bool, triesLeft: Int) {
    guard case .ready = try quizState(), (1...5).contains(slot), let session else { throw IOSVaultFailure.cancelled }
    let previous = session.quizTriesLeft
    try session.chooseQuiz(generation: session.quizGeneration, position: slot - 1)
    return (session.quizTriesLeft == previous, session.quizTriesLeft)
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
