import Foundation
import Security
import UIKit

enum IOSRecoveryMode { case create, restore }

/// OS presentation and wake holds only. Rust owns the draft and quiz.
final class IOSRecoveryOwner {
  private let mode: IOSRecoveryMode
  private let committer: IOSRecoveryCommitter
  private let cleanupFailure: () -> Void
  private let safe: () -> Bool
  private let screenshotShielded: () -> Bool
  private let idle: IOSIdlePreferenceController
  private let wakeOwner = "recovery:\(UUID().uuidString)"
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private(set) var closed = false
  private var started = false
  private var readyForRecovery = false
  private var presentingBackup = false
  private var publicDetached = false
  private var transition: ((IOSSetupBackupPhase) -> Void)?
  private var quizExposed: () -> Bool = { false }
  private var observers: [NSObjectProtocol] = []

  init(mode: IOSRecoveryMode,
       committer: IOSRecoveryCommitter, screenshotShielded: @escaping () -> Bool = { false },
       safe: @escaping () -> Bool,
       cleanupFailure: @escaping () -> Void, idle: IOSIdlePreferenceController = .shared,
       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.mode = mode; self.committer = committer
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
  var testHasRecoverySession: Bool { presentingBackup }
  #endif
  var restoreInputActive: Bool {
    !closed && publicDetached && mode == .restore && presentingBackup
  }

  func configurePublicBackup(
      quizExposed: @escaping () -> Bool = { false },
      transition: @escaping (IOSSetupBackupPhase) -> Void) {
    precondition(Thread.isMainThread && !started)
    self.quizExposed = quizExposed; self.transition = transition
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
    presentingBackup = true
    publicDetached = true
    if mode == .restore { idle.beginSecret(owner: wakeOwner) }
    transition?(mode == .restore ? .restoreInput : .backupIntroduction)
  }

  func returnCredentialChildToChoice() -> Bool { committer.returnToSetupChoice() }
  func rewindCredentialConfirmation() -> Bool { committer.rewindCredentialConfirmation() }
  func resumeCredentialAdvance() throws {
    guard !closed, started, !presentingBackup, safe() else { throw IOSVaultFailure.inactive }
    publicDetached = false
    try committer.resumeSetupCredential()
  }
  func returnToSetupChoice(completion: @escaping () -> Void) {
    guard !closed, started, !presentingBackup, safe() else { finish(.failure(.unavailable)); return }
    publicDetached = true
    completion()
  }

  func suspendRestoreWakeHold() {
    if mode == .restore { idle.endSecret(owner: wakeOwner) }
  }
  func suspendDisplay() { suspendRestoreWakeHold() }
  func close() { finish(.failure(.cancelled)) }
  func interrupt() { finish(.failure(presentingBackup ? .recoveryInterrupted : .inactive)) }

  private func finish(_ result: Result<Void, IOSVaultFailure>) {
    guard !closed else { return }
    closed = true
    readyForRecovery = false
    idle.endSecret(owner: wakeOwner)
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    committer.cancelSetup { [self] cleanup in
      let callback = completion
      completion = nil
      if case .failure = cleanup {
        cleanupFailure()
        callback?(.failure(.storage))
      } else {
        callback?(result)
      }
    }
  }
}
