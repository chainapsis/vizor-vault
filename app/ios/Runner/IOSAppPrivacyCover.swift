import Foundation

/// One engine/window-bound app privacy barrier, independent of operation results.
final class IOSAppPrivacyCover {
  enum State: String { case open, locked, empty, lockUnconfirmed, unavailable }
  private let safe: () -> Bool
  private let state: () -> State
  private let install: () -> Void
  private let release: (@escaping (Bool) -> Void) -> Void
  private let send: ([String: Any]) -> Void
  private var coverEpoch: Int64 = 1
  private var selectionEpoch: Int64 = 1
  private var observedState = State.unavailable
  private var attached = false
  private var waitingForSafe = false
  private var releasing = false
  private(set) var requiresCover = true
  var isPublicGuidance: Bool { observedState == .lockUnconfirmed || observedState == .unavailable }
  var publicGuidanceReleased: Bool {
    !requiresCover && isPublicGuidance
  }

  init(safe: @escaping () -> Bool, state: @escaping () -> State,
       install: @escaping () -> Void, release: @escaping (@escaping (Bool) -> Void) -> Void,
       send: @escaping ([String: Any]) -> Void) {
    self.safe = safe; self.state = state; self.install = install
    self.release = release; self.send = send
  }

  var fields: [String: Any] {
    ["version": 1, "coverEpoch": coverEpoch, "selectionEpoch": selectionEpoch, "state": observedState.rawValue]
  }

  func attach() {
    precondition(Thread.isMainThread)
    attached = true
    // Called asynchronously after the registration reply, never within it.
    require(republish: true)
  }

  func detach() {
    attached = false
    require(republish: true)
  }

  func require(selectionChanged: Bool = false, republish: Bool = false) {
    precondition(Thread.isMainThread)
    install()
    recordInstalledCover(selectionChanged: selectionChanged, republish: republish)
  }

  /// OS/window owners can install the same global cover directly. Record that
  /// fact before W cleanup so its settlement still requires a fresh safe frame.
  func observeInstalledCover() {
    precondition(Thread.isMainThread)
    recordInstalledCover(selectionChanged: false, republish: false)
  }

  private func recordInstalledCover(selectionChanged: Bool, republish: Bool) {
    let next = state()
    let changed = !requiresCover || next != observedState || selectionChanged || republish
    requiresCover = true
    guard changed else { return }
    guard coverEpoch < Int64.max, !selectionChanged || selectionEpoch < Int64.max else {
      attached = false; return
    }
    coverEpoch += 1
    if selectionChanged { selectionEpoch += 1 }
    observedState = next
    if attached { send(fields) }
  }

  /// Open/PIN-change completion does not install a cover or require a frame ACK.
  func observeOperationSettlement() {
    let next = state()
    if requiresCover { require(republish: true) }
    else if next == .unavailable || next == .lockUnconfirmed {
      require(selectionChanged: true)
    } else { observedState = next }
  }

  /// A blocked Ready is retried by a native eligibility transition, never a timer.
  func retryIfSafe() {
    precondition(Thread.isMainThread)
    guard waitingForSafe, requiresCover, attached else { return }
    if state() != observedState {
      waitingForSafe = false
      require(republish: true); return
    }
    guard safe() else { return }
    waitingForSafe = false
    require(republish: true)
  }

  func ready(fields candidate: [String: IOSCredentialWirePacket.Value],
             packet: IOSCredentialWirePacket, reply: @escaping ([String: Any]) -> Void) {
    precondition(Thread.isMainThread)
    guard Set(candidate.keys) == ["version", "coverEpoch", "selectionEpoch", "state"],
          case .integer(1)? = candidate["version"],
          case .integer(let cover)? = candidate["coverEpoch"], cover > 0,
          case .integer(let selection)? = candidate["selectionEpoch"], selection > 0,
          let name = packet.string(candidate["state"], maximum: 16), State(rawValue: name) != nil else {
      reply(["version": 1, "status": "unsafe"]); return
    }
    // Refresh native state before equality; a stale open frame cannot release a fault.
    if state() != observedState { require(republish: true) }
    guard cover == coverEpoch, selection == selectionEpoch, name == observedState.rawValue else {
      var stale = fields; stale["status"] = "stale"; reply(stale); return
    }
    guard attached, safe() else {
      waitingForSafe = true
      reply(["version": 1, "status": "unsafe"]); return
    }
    guard !releasing else { reply(["version": 1, "status": "unsafe"]); return }
    waitingForSafe = false
    releasing = true
    release { [weak self] removed in
      guard let self else { reply(["version": 1, "status": "unsafe"]); return }
      self.releasing = false
      if self.state() != self.observedState { self.require(republish: true) }
      guard cover == self.coverEpoch, selection == self.selectionEpoch,
            name == self.observedState.rawValue, self.state() == self.observedState else {
        var stale = self.fields; stale["status"] = "stale"; reply(stale); return
      }
      guard removed, self.attached, self.safe() else {
        if removed { self.require(republish: true) }
        self.waitingForSafe = true
        reply(["version": 1, "status": "unsafe"]); return
      }
      self.requiresCover = false
      reply(["version": 1, "status": "released"])
    }
  }
}
