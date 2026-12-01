import Foundation

/// The retained reset command owns exclusion through its worker and terminal
/// reply. It cannot retain a scan handle or dispatch any retired flat command.
final class IOSNativeResetWork {
  final class Call {
    let owner: IOSVaultStorageGate.Owner
    let use: IOSVaultStorageGate.Use
    fileprivate var interruption: Bool?
    fileprivate var finishing = false
    fileprivate init(owner: IOSVaultStorageGate.Owner, use: IOSVaultStorageGate.Use) {
      self.owner = owner; self.use = use
    }
    var isCurrent: Bool { interruption == nil && !finishing && use.isCurrent }
    var verifiedInterruption: Bool? { interruption }
  }
  private let gate: IOSVaultStorageGate
  private var call: Call?
  init(gate: IOSVaultStorageGate) { self.gate = gate }
  deinit { call?.owner.abandon() }
  var hasOwner: Bool { call != nil }

  func reserve() throws -> Call {
    precondition(Thread.isMainThread)
    guard call == nil else { throw IOSVaultFailure.busy }
    let owner = try gate.reserveOwner()
    do {
      let value = Call(owner: owner, use: try owner.acquireUse())
      call = value
      return value
    } catch { owner.close(); throw error }
  }

  func interrupt(verified: Bool) {
    precondition(Thread.isMainThread)
    guard let call else { return }
    if !verified { call.use.block() }
    call.interruption = verified
  }

  func finish(_ value: Call, verified: Bool, reply: () -> Void) {
    precondition(Thread.isMainThread)
    guard call === value, !value.finishing else { return }
    value.finishing = true
    if !(value.interruption ?? verified) { value.use.block() }
    reply()
    // A lifecycle callback can reenter during the terminal reply.
    if value.interruption == false { value.use.block() }
    value.use.close(); value.owner.close(); call = nil
  }
}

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
