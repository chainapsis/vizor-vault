import Flutter
import Foundation

/// What the observer needs from the native bridge; tests supply their own.
protocol IOSSecurityLogHost: AnyObject {
  func captureSecurityLogTicket(session: String?) -> IOSSecurityLogTicket?
  func securityLogTicketIsCurrent(_ ticket: IOSSecurityLogTicket) -> Bool
  func securityLogWorkerCurrent(_ ticket: IOSSecurityLogTicket) -> Bool
  func securityLogOneTimeAddressVerification() -> Bool?
  func securityLogAutoLockDelay() -> Int?
}

extension IOSSecurityLogHost {
  func captureSecurityLogTicket() -> IOSSecurityLogTicket? { captureSecurityLogTicket(session: nil) }
}

/// Observes successful native channel outcomes and records only the fixed
/// activity policy in IOSSecurityLogSource. It never delays or changes the
/// observed operation's result.
final class IOSWalletSecurityLogObserver {
  private weak var bridge: IOSSecurityLogHost?
  private let log: IOSWalletSecurityLog

  init(bridge: IOSSecurityLogHost, log: IOSWalletSecurityLog = .shared) { self.bridge = bridge; self.log = log }

  /// The admitted native setup invokes this once after durable completion.
  /// Public read/cancel receipts and Lock returns never record setup events.
  func recordCompletedSetup(mode: IOSRecoverySession.Mode) {
    guard let bridge, let current = bridge.captureSecurityLogTicket(), !current.hidden else { return }
    log.record(current, kind: mode == .create ? .created : .restored) { [weak self] in
      self?.bridge?.securityLogWorkerCurrent(current) == true
    }
  }

  /// Writes waiting wrong-entry counts once the standard vault's log is reachable. An unlock can
  /// still be settling when its reply arrives, so this retries briefly; the count also waits
  /// across the extra-word vault, and the next Security log request or foreground return writes it.
  func flushClearedFailures() {
    DispatchQueue.main.async { [weak self] in self?.flushClearedFailures(retries: 20) }
  }

  private func flushClearedFailures(retries: Int) {
    guard let bridge else { return }
    let retry = Self.flushStep(capture: { bridge.captureSecurityLogTicket() }) { ticket, count, failed in
      log.record(ticket, kind: .failedUnlock, count: count, failed: failed) { [weak self] in
        self?.bridge?.securityLogWorkerCurrent(ticket) == true
      }
    }
    if retry, retries > 0 {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
        self?.flushClearedFailures(retries: retries - 1)
      }
    }
  }

  /// One attempt to write the waiting count. Returns true when the standard vault's log is not
  /// reachable yet; a write that does not happen puts the count back.
  static func flushStep(
    capture: () -> IOSSecurityLogTicket?,
    record: (IOSSecurityLogTicket, Int, @escaping () -> Void) -> Void
  ) -> Bool {
    guard IOSClearedFailureReports.pending() > 0 else { return false }
    guard let ticket = capture(), !ticket.hidden else { return true }
    let count = IOSClearedFailureReports.take()
    guard count > 0 else { return false }
    record(ticket, count) { IOSClearedFailureReports.restore(count) }
    return false
  }

  private static func error(code: String, message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  func wrap(_ call: FlutterMethodCall, original: @escaping FlutterResult) -> FlutterResult {
    guard IOSSecurityLogSource.methods.contains(call.method), let bridge else { return original }
    let initial = bridge.captureSecurityLogTicket()
    let previous: Bool? = call.method == "oneTimeAddressVerificationSet"
      ? bridge.securityLogOneTimeAddressVerification() : nil
    let previousDelay = initial != nil && call.method == "autoLockSet"
      ? bridge.securityLogAutoLockDelay() : nil
    let deliveredGate = NSLock()
    var delivered = false
    return { [weak self] value in
      deliveredGate.lock(); let first = !delivered; delivered = true; deliveredGate.unlock()
      if first, let self, let bridge = self.bridge,
         let kind = IOSSecurityLogSource.event(
          method: call.method, arguments: call.arguments, response: value,
          previousEnabled: previous,
          eligibleAtStart: initial != nil, previousDelaySeconds: previousDelay),
         let current = call.method == "finishSharedSpend" ? initial :
            IOSSecurityLogSource.completionSession(
              method: call.method, initial: initial?.session, response: value)
              .flatMap { bridge.captureSecurityLogTicket(session: $0) },
         initial?.hidden == current.hidden, initial?.walletID == current.walletID {
        log.record(current, kind: kind) { [weak self] in
          self?.bridge?.securityLogWorkerCurrent(current) == true
        }
      }
      original(value)
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) -> Bool {
    guard call.method == "securityLogRead" || call.method == "securityLogRecordSignal" else {
      return false
    }
    // Any log request from Flutter is a moment the standard vault's log may be reachable again.
    // Queue that write now, on this main-thread call, so a read queued next sees it.
    flushClearedFailures(retries: 20)
    let signal = call.method == "securityLogRecordSignal"
    guard let (session, kind) = IOSSecurityLogSource.request(call.arguments, signal: signal) else {
      result(Self.error(
        code: "invalid_argument", message: "Invalid local event request."))
      return true
    }
    guard let bridge, let ticket = bridge.captureSecurityLogTicket(session: session) else {
      result(Self.error(
        code: "vault_unavailable", message: "Local events are unavailable now."))
      return true
    }
    if let kind {
      log.record(ticket, kind: kind) { [weak self] in
        self?.bridge?.securityLogWorkerCurrent(ticket) == true
      }
      result(nil)
    } else {
      log.read(
        ticket,
        current: { [weak self] in
          self?.bridge?.securityLogWorkerCurrent(ticket) == true
        }
      ) { [weak self] events in
        DispatchQueue.main.async {
          guard let bridge = self?.bridge,
                bridge.securityLogTicketIsCurrent(ticket) else {
            result(Self.error(
              code: "vault_cancelled", message: "Local events are unavailable now."))
            return
          }
          switch events {
          case .success(let values):
            result(["version": 1, "session": session, "events": values.map(\.channelValue)])
          case .failure:
            result(Self.error(
              code: "vault_unavailable", message: "Local events could not be read."))
          }
        }
      }
    }
    return true
  }
}
