import Foundation

/// One engine/window-bound app privacy barrier, independent of operation results.
final class IOSAppPrivacyCover {
  enum State: String { case open, locked, empty, lockUnconfirmed, unavailable }
  private let safe: () -> Bool
  private let state: () -> State
  private let install: () -> Void
  private let release: () -> Void
  private let send: ([String: Any]) -> Void
  private var coverEpoch: Int64 = 1
  private var selectionEpoch: Int64 = 1
  private var observedState = State.unavailable
  private var attached = false
  private(set) var requiresCover = true
  var publicGuidanceReleased: Bool {
    !requiresCover && (observedState == .lockUnconfirmed || observedState == .unavailable)
  }

  init(safe: @escaping () -> Bool, state: @escaping () -> State,
       install: @escaping () -> Void, release: @escaping () -> Void,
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

  func ready(fields candidate: [String: IOSCredentialWirePacket.Value],
             packet: IOSCredentialWirePacket) -> [String: Any] {
    precondition(Thread.isMainThread)
    guard Set(candidate.keys) == ["version", "coverEpoch", "selectionEpoch", "state"],
          case .integer(1)? = candidate["version"],
          case .integer(let cover)? = candidate["coverEpoch"], cover > 0,
          case .integer(let selection)? = candidate["selectionEpoch"], selection > 0,
          let name = packet.string(candidate["state"], maximum: 16), State(rawValue: name) != nil else {
      return ["version": 1, "status": "unsafe"]
    }
    // Refresh native state before equality; a stale open frame cannot release a fault.
    if state() != observedState { require(republish: true) }
    guard cover == coverEpoch, selection == selectionEpoch, name == observedState.rawValue else {
      var stale = fields; stale["status"] = "stale"; return stale
    }
    guard attached, safe() else { return ["version": 1, "status": "unsafe"] }
    requiresCover = false
    release()
    return ["version": 1, "status": "released"]
  }
}
