import Foundation

// Per-operation records. The coordinator owns the live instances and schedules their retirement.
extension IOSVaultCoordinator {
  typealias NativeCompletion = (Result<IOSVaultReadResult, IOSVaultFailure>) -> Void

  enum Intent {
    case create(VaultNativeToken, IOSVaultAnswers, IOSViewingInstallOwner)
    case read(IOSVaultReadIntent)
    case exportAccount(IOSAccountExportOwner)
    case inspect
  }

  enum ViewingBootstrapState {
    case unattempted
    case retryRequired(IOSVaultFailure)
    case ready
    case invalidated
  }

  final class Custody {
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    let ownsRoot: Bool
    init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use, ownsRoot: Bool) {
      self.owner = owner; self.use = use; self.ownsRoot = ownsRoot
    }
    var isCurrent: Bool { use.isCurrent }
    func close(released: Bool) {
      precondition(Thread.isMainThread)
      if !released { use.block() }
      if ownsRoot { owner.close() }
      use.close()
    }
  }

  final class Operation {
    enum ResponseStage { case raw, rendering, display }
    let ticket: IOSVaultLifetime.Ticket
    let intent: Intent
    let custody: Custody
    var completion: NativeCompletion?
    var timer: DispatchWorkItem?
    var ready: Result<IOSVaultReadResult, IOSVaultFailure>?
    var response: IOSVaultReadResult?
    var passphraseAttempt: PassphraseAttempt?
    let diagnostics: IOSPhraseDiagnosticTrace?
    var delivered = false
    var responseStage = ResponseStage.raw
    var selectedGrantCleanupPending = false
    var phraseRead: (() -> Void)?
    var cancelPhraseRead: (() -> Void)?
    var accountAuthorizationPending = false
    var deferredRetirement: (failure: IOSVaultFailure?, invalidateViewing: Bool)?

    init(ticket: IOSVaultLifetime.Ticket, intent: Intent, custody: Custody,
         diagnostics: IOSPhraseDiagnosticTrace? = nil,
         completion: @escaping NativeCompletion) {
      self.ticket = ticket
      self.intent = intent
      self.custody = custody
      self.completion = completion
      self.diagnostics = diagnostics
    }
  }

  final class PassphraseAttempt {
    let id = UUID()
    let deadline: TimeInterval
    private let lock = NSLock()
    private var active = true
    var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
    var timer: DispatchWorkItem?

    init(deadline: TimeInterval, completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
      self.deadline = deadline
      self.completion = completion
    }

    func isCurrent(now: () -> TimeInterval) -> Bool {
      lock.lock(); defer { lock.unlock() }
      return active && now() < deadline
    }

    func cancel() {
      lock.lock(); active = false; lock.unlock()
      timer?.cancel()
    }
  }

  final class PhraseDisplay {
    let ticket: IOSVaultLifetime.Ticket
    let owner: IOSPhraseOwner
    let words: IOSPhraseWords
    let custody: Custody

    init(ticket: IOSVaultLifetime.Ticket, owner: IOSPhraseOwner,
         words: IOSPhraseWords, custody: Custody) {
      self.ticket = ticket
      self.owner = owner
      self.words = words
      self.custody = custody
    }
  }

  final class NetworkActivation {
    let target: IOSVaultNetwork
    let owner: IOSVaultStorageGate.Owner
    let sourceEpoch: UInt64
    let selectionSession: IOSWalletSelectionSession
    let current: () -> Bool
    let deadline: TimeInterval
    var token: VaultNativeToken?
    var generation: IOSWalletBytes?
    init(
      target: IOSVaultNetwork,
      owner: IOSVaultStorageGate.Owner,
      epoch: UInt64,
      selectionSession: IOSWalletSelectionSession,
      current: @escaping () -> Bool,
      deadline: TimeInterval
    ) {
      self.target = target; self.owner = owner; sourceEpoch = epoch
      self.selectionSession = selectionSession; self.current = current; self.deadline = deadline
    }
    func clearToken() {
      if token != nil { withUnsafeMutableBytes(of: &token!) { IOSSharedSpendBytes.erase($0) } }
      token = nil
    }
    deinit { clearToken() }
  }
}
