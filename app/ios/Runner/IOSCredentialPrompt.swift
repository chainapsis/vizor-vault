import Foundation

/// Await one bounded submission for the current native security phase.
final class IOSCredentialPrompt {
  typealias Completion = (Result<IOSWalletPIN, IOSVaultFailure>) -> Void
  private(set) var purpose: IOSWalletPINPurpose
  private(set) var method: IOSWalletCredentialMethod
  private(set) var feedback: IOSWalletPINFeedback
  private let allowsMethodSelection: Bool
  private var completion: Completion?
  private var inFlightCancellation: Completion?
  private var current: () -> Bool = { false }
  private var challenge: (() -> Void)?
  private var settled: (() -> Void)?
  private var interrupted: ((IOSVaultFailure) -> Void)?
  private var closed = false
  private(set) var isAwaitingUnlockBiometrics = false
  private(set) var biometricRetryFeedback: IOSWalletPINFeedback = .biometricCancelled
  private(set) var biometricEnrollmentRetired = false
  var isCurrent: Bool { !closed && current() }
  #if DEBUG
  var testPurpose: IOSWalletPINPurpose { purpose }
  var testMethod: IOSWalletCredentialMethod { method }
  var testFeedback: IOSWalletPINFeedback { feedback }
  var testPhaseChanged: ((IOSWalletPINPurpose, IOSWalletPINFeedback) -> Void)?
  #endif

  init(purpose: IOSWalletPINPurpose, feedback: IOSWalletPINFeedback = .none,
       credentialMethod: IOSWalletCredentialMethod = .pin,
       allowsMethodSelection: Bool = false,
       completion: @escaping Completion) {
    self.purpose = purpose; self.feedback = feedback; method = credentialMethod
    self.allowsMethodSelection = allowsMethodSelection; self.completion = completion
  }

  func admit(current: @escaping () -> Bool, challenge: @escaping () -> Void,
             interrupted: @escaping (IOSVaultFailure) -> Void, settled: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    self.current = current; self.challenge = challenge; self.settled = settled
    self.interrupted = interrupted
  }

  func accepts(_ candidate: IOSWalletCredentialMethod) -> Bool {
    candidate == method || (purpose == .unlock && allowsMethodSelection)
  }

  func submit(_ input: IOSWalletPIN) {
    precondition(Thread.isMainThread)
    guard isCurrent, accepts(input.method), let callback = completion else { input.erase(); return }
    method = input.method
    completion = nil; inFlightCancellation = callback
    callback(.success(input))
  }

  func confirmationMismatch() {
    feedback = .confirmationMismatch
    challenge?()
  }

  func noteBiometricEnrollmentRetired() { biometricEnrollmentRetired = true }

  func replace(purpose: IOSWalletPINPurpose, feedback: IOSWalletPINFeedback,
               credentialMethod: IOSWalletCredentialMethod? = nil,
               completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    guard !closed else { completion(.failure(.inactive)); return }
    self.purpose = purpose; self.feedback = feedback
    if let credentialMethod { method = credentialMethod }
    self.completion = completion; inFlightCancellation = nil
    isAwaitingUnlockBiometrics = false
    #if DEBUG
    testPhaseChanged?(purpose, feedback)
    #endif
    challenge?()
  }

  func beginBiometrics(_ presentation: IOSVaultBiometrics.Presentation? = nil) throws {
    precondition(Thread.isMainThread)
    guard isCurrent else { throw IOSVaultFailure.cancelled }
    isAwaitingUnlockBiometrics = purpose == .unlock
    switch presentation?.availability {
    case .lockedOut: biometricRetryFeedback = .biometricsLockedOut
    case .unavailable:
      switch presentation?.displayName {
      case "Face ID": biometricRetryFeedback = .faceIDUnavailable
      case "Touch ID": biometricRetryFeedback = .touchIDUnavailable
      default: biometricRetryFeedback = .biometricsUnavailable
      }
    default: biometricRetryFeedback = .biometricCancelled
    }
  }

  func interrupt(_ failure: IOSVaultFailure = .cancelled) {
    precondition(Thread.isMainThread)
    guard !closed else { return }
    closed = true
    interrupted?(failure)
    let callback = completion ?? inFlightCancellation
    completion = nil; inFlightCancellation = nil
    callback?(.failure(failure))
  }

  /// Native worker/candidate cleanup has settled; independent of any app frame.
  func settle() {
    precondition(Thread.isMainThread)
    closed = true; completion = nil; inFlightCancellation = nil
    challenge = nil; interrupted = nil; current = { false }
    let callback = settled; settled = nil
    callback?()
  }
}
