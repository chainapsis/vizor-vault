import Foundation

enum IOSVaultRetirementStatus: String { case removed, cancelled, absent }

protocol IOSVaultRetirementScheduling {
  func worker(_ action: @escaping () -> Void)
  func main(_ action: @escaping () -> Void)
}

final class IOSVaultRetirementScheduler: IOSVaultRetirementScheduling {
  private let queue = DispatchQueue(label: "com.chainapsis.seal.vault-retirement")
  func worker(_ action: @escaping () -> Void) { queue.async(execute: action) }
  func main(_ action: @escaping () -> Void) { DispatchQueue.main.async(execute: action) }
}

/// Main-thread intent owns the reservation. Its serial worker alone prepares,
/// mutates and closes the held identity; commitment survives UI interruption.
final class IOSVaultRetirementFlow {
  typealias Completion = (Result<IOSVaultRetirementStatus, IOSVaultFailure>) -> Void
  private enum Phase { case new, preflight, confirming, committed, closing, closed }
  let id: String
  private let gate: IOSVaultStorageGate
  private let scheduler: IOSVaultRetirementScheduling
  private var foreground: (() -> Bool)?
  private var presentationCurrent: (() -> Bool)?
  private var prepare: ((IOSVaultStorageGate.Removal) throws -> IOSPreparedVaultExpectationRemoval)?
  private var perform: ((IOSVaultStorageGate.Removal, IOSPreparedVaultExpectationRemoval) throws -> Void)?
  private var finalize: ((IOSVaultStorageGate.Removal) throws -> Void)?
  private var present: ((@escaping () -> Void, @escaping () -> Void) throws -> Void)?
  private var disable: (() -> Void)?
  private var dismiss: ((@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void)?
  private var phase = Phase.new
  private var reservation: IOSVaultStorageGate.Removal?
  private var prepared: IOSPreparedVaultExpectationRemoval?
  private var cancellation = false
  private var finishing = false
  private var terminal: Result<IOSVaultRetirementStatus, IOSVaultFailure>?
  private var launchReply: Completion?
  private var waiters: [Completion] = []
  var isClosed: Bool { phase == .closed }
  var hasTerminal: Bool { terminal != nil }

  init(id: String, gate: IOSVaultStorageGate,
       scheduler: IOSVaultRetirementScheduling = IOSVaultRetirementScheduler(),
       foreground: @escaping () -> Bool, presentationCurrent: @escaping () -> Bool,
       prepare: @escaping (IOSVaultStorageGate.Removal) throws -> IOSPreparedVaultExpectationRemoval,
       perform: @escaping (IOSVaultStorageGate.Removal, IOSPreparedVaultExpectationRemoval) throws -> Void,
       finalize: @escaping (IOSVaultStorageGate.Removal) throws -> Void,
       present: @escaping (@escaping () -> Void, @escaping () -> Void) throws -> Void,
       disable: @escaping () -> Void,
       dismiss: @escaping (@escaping (Result<Void, IOSVaultFailure>) -> Void) -> Void) {
    self.id = id; self.gate = gate; self.scheduler = scheduler
    self.foreground = foreground; self.presentationCurrent = presentationCurrent
    self.prepare = prepare; self.perform = perform; self.finalize = finalize; self.present = present
    self.disable = disable; self.dismiss = dismiss
  }

  func start(completion: @escaping Completion) {
    precondition(Thread.isMainThread && phase == .new)
    launchReply = completion
    do { reservation = try gate.reserveRemoval() }
    catch { finish(.failure((error as? IOSVaultFailure) ?? .storage)); return }
    phase = .preflight
    let reservation = self.reservation!, prepare = self.prepare!
    scheduler.worker {
      let opened = Result { try prepare(reservation) }
      self.scheduler.main {
        self.prepared = try? opened.get()
        guard self.prepared != nil else { self.finish(.failure(.storage)); return }
        guard !self.cancellation, self.foreground?() == true else {
          self.closePrepared(.success(.cancelled)); return
        }
        self.phase = .confirming
        do { try self.present?({ self.confirm() }, { self.cancel { _ in } }) }
        catch {
          self.closePrepared((error as? IOSVaultFailure) == .storage ? .failure(.storage) : .success(.cancelled))
        }
      }
    }
  }

  /// Only the native controller receives this action; there is no channel API.
  func confirm() {
    precondition(Thread.isMainThread)
    guard phase == .confirming else { return }
    guard foreground?() == true, presentationCurrent?() == true else { cancel { _ in }; return }
    // Commit intent before UI callbacks or queueing so reentry cannot cancel it.
    phase = .committed
    disable?()
    guard let reservation, let owned = prepared, let perform else { finish(.failure(.storage)); return }
    scheduler.worker {
      var result: Result<IOSVaultRetirementStatus, IOSVaultFailure>
      do { try perform(reservation, owned); result = .success(.removed) }
      catch { result = .failure(.storage) }
      let closed = Result { try owned.close() }
      if case .failure = closed { result = .failure(.storage) }
      if case .success(.removed) = result {
        do {
          guard let finalize = self.finalize else { throw IOSVaultFailure.storage }
          try finalize(reservation)
        } catch { reservation.block(); result = .failure(.storage) }
      }
      let delivered = result
      self.scheduler.main {
        if case .success = closed { self.prepared = nil }
        self.finish(delivered)
      }
    }
  }

  func cancel(completion: @escaping Completion) {
    precondition(Thread.isMainThread)
    if let terminal { completion(terminal); return }
    guard waiters.count < 64 else { completion(.failure(.busy)); return }
    waiters.append(completion)
    switch phase {
    case .preflight: cancellation = true
    case .confirming: closePrepared(.success(.cancelled))
    case .committed, .closing: break
    case .new: finish(.failure(.storage))
    case .closed: preconditionFailure("Closed retirement requires an immutable receipt")
    }
  }

  func replay(completion: Completion) {
    precondition(Thread.isMainThread)
    completion(terminal ?? .failure(.busy))
  }

  private func closePrepared(_ outcome: Result<IOSVaultRetirementStatus, IOSVaultFailure>) {
    phase = .closing
    disable?()
    let owned = prepared
    scheduler.worker {
      let closed = Result { try owned?.close() }
      self.scheduler.main {
        if case .success = closed { self.prepared = nil; self.finish(outcome) }
        else { self.finish(.failure(.storage)) }
      }
    }
  }

  private func finish(_ outcome: Result<IOSVaultRetirementStatus, IOSVaultFailure>) {
    precondition(Thread.isMainThread)
    guard !finishing, !isClosed else { return }
    finishing = true; phase = .closing
    if case .failure(.storage) = outcome { reservation?.block() }
    var dismissed = false
    let closed: (Result<Void, IOSVaultFailure>) -> Void = { cleanup in
      precondition(Thread.isMainThread)
      guard !dismissed else { return }
      dismissed = true
      let result: Result<IOSVaultRetirementStatus, IOSVaultFailure>
      if case .success = cleanup { result = outcome }
      else { self.reservation?.block(); result = .failure(.storage) }
      self.terminal = result
      let launch = self.launchReply; self.launchReply = nil
      let callbacks = self.waiters; self.waiters.removeAll()
      // Cache only the immutable status and any unverified file resource.
      // Never retain an old UIKit controller, bridge or Flutter result closure.
      self.foreground = nil; self.presentationCurrent = nil; self.prepare = nil; self.perform = nil; self.finalize = nil
      self.present = nil; self.disable = nil; self.dismiss = nil
      launch?(result)
      callbacks.forEach { $0(result) }
      self.reservation?.close(); self.reservation = nil; self.phase = .closed
    }
    if let dismiss { dismiss(closed) } else { closed(.success(())) }
  }
}

/// Process replay does not consume a receipt or cancel a different operation.
final class IOSVaultRetirementRegistry {
  static let process = IOSVaultRetirementRegistry()
  private var current: IOSVaultRetirementFlow?
  func launch(id: String, create: () throws -> IOSVaultRetirementFlow,
              completion: @escaping IOSVaultRetirementFlow.Completion) {
    precondition(Thread.isMainThread)
    if let current, current.id == id, current.hasTerminal { current.replay(completion: completion); return }
    guard current == nil || current!.isClosed else { completion(.failure(.busy)); return }
    do {
      let flow = try create()
      precondition(flow.id == id)
      current = flow; flow.start(completion: completion)
    } catch { completion(.failure((error as? IOSVaultFailure) ?? .storage)) }
  }
  func cancel(id: String, completion: @escaping IOSVaultRetirementFlow.Completion) {
    precondition(Thread.isMainThread)
    guard let current, current.id == id else { completion(.success(.absent)); return }
    current.cancel(completion: completion)
  }
  func interrupt() {
    precondition(Thread.isMainThread)
    current?.cancel { _ in }
  }
}
