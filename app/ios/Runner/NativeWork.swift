import Foundation

/// One generic call remains admitted through worker execution, main-thread
/// validation and reply. Its root survives between calls for a live session.
final class IOSGenericNativeWork {
  enum Outcome { case retain(String?), release, fault }
  final class Call {
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    let priorHandle: String?
    fileprivate var interrupted: Bool?
    fileprivate var finishing = false
    fileprivate init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use, priorHandle: String?) {
      self.owner = owner; self.use = use; self.priorHandle = priorHandle
    }
    var isCurrent: Bool {
      precondition(Thread.isMainThread)
      return interrupted == nil && !finishing && use.isCurrent
    }
    var verifiedInterruption: Bool? {
      precondition(Thread.isMainThread)
      return interrupted
    }
  }
  private let gate: IOSVaultStorageGate
  private var owner: IOSVaultStorageGate.Owner?
  private var handle: String?
  private var call: Call?
  init(gate: IOSVaultStorageGate) { self.gate = gate }
  deinit { owner?.abandon() }
  var hasOwner: Bool { owner != nil }
  var hasPendingCall: Bool { call != nil }
  func storageOwner(for handle: String) -> IOSVaultStorageGate.Owner? {
    guard self.handle == handle, owner?.isCurrent == true, call?.interrupted == nil else { return nil }
    return owner
  }
  func reserve() throws -> Call {
    precondition(Thread.isMainThread)
    guard call == nil else { throw IOSVaultFailure.busy }
    let root: IOSVaultStorageGate.Owner
    if let owner { root = owner }
    else { root = try gate.reserveOwner(); owner = root }
    do {
      let value = Call(owner: root, use: try root.acquireUse(), priorHandle: handle)
      call = value
      return value
    } catch {
      if handle == nil { root.close(); owner = nil }
      throw error
    }
  }
  /// Reset and logical camera revocation have already run while the root is held.
  /// An accepted worker/main callback still owns its counted use until finish.
  func interrupt(verified: Bool) {
    precondition(Thread.isMainThread)
    guard let owner else { return }
    if !verified { owner.block() }
    handle = nil
    if let call { call.interrupted = verified }
    else { owner.close(); self.owner = nil }
  }
  func finish(_ value: Call, outcome: Outcome, reply: () -> Void) {
    precondition(Thread.isMainThread)
    guard call === value, !value.finishing else { return }
    value.finishing = true
    let terminal: Outcome
    if let verified = value.interrupted { terminal = verified ? .release : .fault }
    else { terminal = outcome }
    switch terminal {
    case .fault: value.use.block()
    case .retain(let handle): self.handle = handle
    case .release: self.handle = nil
    }
    // Reentry cannot dispatch another command or removal during the reply.
    reply()
    let finalOutcome: Outcome
    if let verified = value.interrupted { finalOutcome = verified ? .release : .fault }
    else { finalOutcome = terminal }
    if case .fault = finalOutcome { value.use.block() }
    value.use.close()
    call = nil
    switch finalOutcome {
    case .retain: break
    case .release, .fault: handle = nil; value.owner.close(); owner = nil
    }
  }
}

/// OS permission is not custody authorization, but a live system prompt must
/// remain excluded from destructive intent until its exact callback returns.
final class IOSCameraPermissionOwner {
  private final class Request {
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    var reply: ((Bool) -> Void)?
    var interrupted = false
    var finished = false
    let waitForForegroundReturn: Bool
    var sawInactive = false
    var returnedToForeground = false
    var granted: Bool?
    init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use,
         waitForForegroundReturn: Bool, reply: @escaping (Bool) -> Void) {
      self.owner = owner; self.use = use; self.waitForForegroundReturn = waitForForegroundReturn; self.reply = reply
    }
  }
  private let gate: IOSVaultStorageGate
  private var current: Request?
  init(gate: IOSVaultStorageGate) { self.gate = gate }
  var isPending: Bool { current != nil }
  func request(_ osRequest: (@escaping (Bool) -> Void) -> Void,
               waitForForegroundReturn: Bool = false, reply: @escaping (Bool) -> Void) throws {
    precondition(Thread.isMainThread)
    guard current == nil else { throw IOSVaultFailure.busy }
    let owner = try gate.reserveOwner()
    let use: IOSVaultStorageGate.Use
    do { use = try owner.acquireUse() } catch { owner.close(); throw error }
    let request = Request(owner: owner, use: use, waitForForegroundReturn: waitForForegroundReturn, reply: reply)
    current = request
    osRequest { granted in
      if Thread.isMainThread { self.receive(request, granted: granted) }
      else { DispatchQueue.main.async { self.receive(request, granted: granted) } }
    }
  }
  func willResignActive() {
    precondition(Thread.isMainThread)
    guard let current, current.waitForForegroundReturn, !current.interrupted else { return }
    current.sawInactive = true
    current.returnedToForeground = false
  }
  func didBecomeActive() {
    precondition(Thread.isMainThread)
    guard let current, current.sawInactive, !current.interrupted else { return }
    current.returnedToForeground = true
    finishIfReady(current)
  }
  func interrupt() {
    precondition(Thread.isMainThread)
    guard let current else { return }
    current.interrupted = true
    let reply = current.reply; current.reply = nil
    reply?(false)
    // The OS callback can still be outstanding. Keep both root and use.
    finishIfReady(current)
  }
  private func receive(_ request: Request, granted: Bool) {
    precondition(Thread.isMainThread)
    guard current === request, !request.finished, request.granted == nil else { return }
    request.granted = granted
    finishIfReady(request)
  }
  private func finishIfReady(_ request: Request) {
    precondition(Thread.isMainThread)
    guard current === request, !request.finished, let granted = request.granted else { return }
    // A first-use OS callback can arrive before the prompt's inactive/active
    // callbacks. Keep the keyless exclusion until that foreground return.
    guard request.interrupted || !request.waitForForegroundReturn || request.returnedToForeground else { return }
    request.finished = true
    let reply = request.reply; request.reply = nil
    reply?(granted && !request.interrupted && request.use.isCurrent)
    request.owner.close(); request.use.close()
    current = nil
  }
}

/// Detached shutdown owns the use even when the platform view is destroyed.
/// The session queue also drains a startRunning call accepted before closure.
enum IOSCameraShutdown {
  static func stop(on queue: DispatchQueue, use: IOSVaultStorageGate.Use?,
                   isRunning: @escaping () -> Bool, stopRunning: @escaping () -> Void,
                   completion: (() -> Void)? = nil) {
    queue.async {
      if isRunning() { stopRunning() }
      let stopped = !isRunning()
      DispatchQueue.main.async {
        if !stopped { use?.block() }
        use?.close()
        completion?()
      }
    }
  }
}
