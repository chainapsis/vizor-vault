import Foundation

/// One current-only public frame on the shared channel. This owns visual proof
/// only; a waiting ACK cannot settle storage or admit a protected operation.
final class IOSCredentialPublicSurface {
  enum Surface: String { case waiting, home, entryFailure, lockFailure, welcome }
  final class Ticket {
    fileprivate let epoch: Int64
    fileprivate var revision: Int64 = 1
    fileprivate var surface: Surface
    fileprivate let current: (Surface) -> Bool
    fileprivate var rendered = false
    fileprivate var renderedSurface: Surface?
    fileprivate var sending = false
    fileprivate var attempted = false
    fileprivate var waiters: [(Bool) -> Void] = []
    fileprivate init(epoch: Int64, surface: Surface, current: @escaping (Surface) -> Bool) {
      self.epoch = epoch; self.surface = surface; self.current = current
    }
    var event: [String: Any] {
      ["version": 2, "epoch": epoch, "revision": revision, "surface": surface.rawValue]
    }
  }
  typealias Send = ([String: Any], @escaping (Any?) -> Void) -> Void
  private static var nextEpoch: Int64 = 0
  private let safe: () -> Bool
  private let cover: () -> Void
  private let changed: () -> Void
  private let fault: () -> Void
  private let send: Send
  private var ready = false
  private var invalidated = false
  private(set) var ticket: Ticket?

  init(safe: @escaping () -> Bool, cover: @escaping () -> Void,
       changed: @escaping () -> Void, fault: @escaping () -> Void,
       send: @escaping Send) {
    self.safe = safe; self.cover = cover; self.changed = changed
    self.fault = fault; self.send = send
  }

  var requiresCover: Bool { invalidated || ticket.map { !$0.rendered || !safe() } == true }

  func begin(_ surface: Surface, current: @escaping (Surface) -> Bool) throws -> Ticket {
    precondition(Thread.isMainThread)
    cover()
    guard !invalidated, Self.nextEpoch < Int64.max else { throw IOSVaultFailure.storage }
    if let old = ticket { finishWaiters(old, safe: false) }
    Self.nextEpoch += 1
    let ticket = Ticket(epoch: Self.nextEpoch, surface: surface, current: current)
    self.ticket = ticket
    publish(ticket)
    return ticket
  }

  func show(_ surface: Surface, on ticket: Ticket) {
    precondition(Thread.isMainThread)
    guard self.ticket === ticket, !invalidated else { return }
    cover()
    guard ticket.revision < Int64.max else { fail(); return }
    finishWaiters(ticket, safe: false)
    ticket.revision += 1; ticket.surface = surface
    ticket.rendered = false; ticket.sending = false
    ticket.renderedSurface = nil
    ticket.attempted = false
    publish(ticket)
  }

  func awaitFrame(_ ticket: Ticket, completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    guard self.ticket === ticket, !invalidated else { completion(false); return }
    if ticket.rendered, let surface = ticket.renderedSurface, safe(), ticket.current(surface) { completion(true) }
    else { ticket.waiters.append(completion); publish(ticket) }
  }

  func retire(_ ticket: Ticket) {
    precondition(Thread.isMainThread)
    guard self.ticket === ticket, ticket.rendered, !invalidated else { return }
    self.ticket = nil; changed()
  }

  func retireUnderOpaqueSuccessor(_ ticket: Ticket) {
    precondition(Thread.isMainThread)
    guard self.ticket === ticket else { return }
    cover(); self.ticket = nil
    finishWaiters(ticket, safe: false)
  }

  /// Call only under the native opaque cover during engine replacement.
  func detach() {
    precondition(Thread.isMainThread)
    cover(); ready = false
    if let ticket { finishWaiters(ticket, safe: false) }
    ticket = nil
  }

  func willResignActive() {
    precondition(Thread.isMainThread)
    cover(); ready = false
    if let ticket { fenceAttempt(ticket) }
  }

  func attach(_ arguments: Any?) -> Bool {
    precondition(Thread.isMainThread)
    guard let map = arguments as? [String: Any], Set(map.keys) == ["version"],
          Self.integer(map["version"]) == 2 else { return false }
    let wasReady = ready
    guard !wasReady else { return true }
    // Fence queued old replies before readiness becomes observable. Only the
    // publication waits until after the attach result has been returned.
    if let ticket { fenceAttempt(ticket) }
    ready = true
    // Never hold the attach result hostage to a Flutter frame.
    DispatchQueue.main.async { [weak self] in
      guard let self, let ticket = self.ticket else { return }
      self.publish(ticket)
    }
    return true
  }

  private func fenceAttempt(_ ticket: Ticket) {
    if ticket.attempted {
      guard ticket.revision < Int64.max else { fail(); return }
      ticket.revision += 1
    }
    ticket.sending = false; ticket.attempted = false
    ticket.rendered = false; ticket.renderedSurface = nil
  }

  /// Capture safety may return without a Dart lifecycle transition. Only this
  /// already-ready engine's public visual work can continue; no secret route
  /// or authorization is activated by this signal.
  func didBecomeSafe() {
    precondition(Thread.isMainThread)
    guard ready, safe(), !invalidated, let ticket else { return }
    if ticket.rendered, let surface = ticket.renderedSurface {
      guard ticket.current(surface) else { fail(); return }
      finishWaiters(ticket, safe: true); changed()
    } else { publish(ticket) }
  }

  private func publish(_ ticket: Ticket) {
    guard self.ticket === ticket, ready, !invalidated, !ticket.sending,
          !ticket.rendered, safe() else { return }
    guard ticket.current(ticket.surface) else { fail(); return }
    ticket.sending = true
    ticket.attempted = true
    let revision = ticket.revision
    let surface = ticket.surface
    send(ticket.event) { [weak self, weak ticket] reply in
      DispatchQueue.main.async {
        guard let self, let ticket, self.ticket === ticket,
              ticket.revision == revision, ticket.surface == surface,
              ticket.sending, !self.invalidated else { return }
        ticket.sending = false
        guard let map = reply as? [String: Any],
              Set(map.keys) == ["version", "epoch", "revision", "surface", "rendered"],
              Self.integer(map["version"]) == 2,
              Self.integer(map["epoch"]) == ticket.epoch,
              Self.integer(map["revision"]) == revision,
              let rawSurface = map["surface"] as? String,
              let renderedSurface = Surface(rawValue: rawSurface),
              (renderedSurface == surface || (surface == .home && renderedSurface == .entryFailure)),
              let rendered = map["rendered"] as? NSNumber,
              CFGetTypeID(rendered) == CFBooleanGetTypeID() else { self.fail(); return }
        guard rendered.boolValue else { self.ready = false; self.cover(); return }
        guard ticket.current(renderedSurface) else { self.fail(); return }
        guard self.safe() else {
          // Native capture can race a true opaque public ACK without changing
          // Dart lifecycle. Retain only that public proof while covered. Actual
          // inactivity cleared readiness and still requires a fresh attach.
          if self.ready { ticket.rendered = true; ticket.renderedSurface = renderedSurface }
          self.cover(); return
        }
        ticket.rendered = true
        ticket.renderedSurface = renderedSurface
        self.finishWaiters(ticket, safe: true)
        self.changed()
      }
    }
  }

  private func finishWaiters(_ ticket: Ticket, safe: Bool) {
    let waiters = ticket.waiters; ticket.waiters.removeAll()
    waiters.forEach { $0(safe) }
  }

  private func fail() {
    cover(); invalidated = true
    if let ticket { finishWaiters(ticket, safe: false) }
    fault()
  }

  private static func integer(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          number.int64Value > 0, number.uint64Value <= UInt64(Int64.max) else { return nil }
    return number.int64Value
  }
}
