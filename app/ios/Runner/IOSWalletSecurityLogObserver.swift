import Flutter
import Foundation

/// Observes successful native channel outcomes and records only the fixed
/// activity policy in IOSSecurityLogSource. It never delays or changes the
/// observed operation's result.
final class IOSWalletSecurityLogObserver {
  private weak var bridge: NativeBridge?

  init(bridge: NativeBridge) { self.bridge = bridge }

  /// The admitted native setup invokes this once after durable completion.
  /// Public read/cancel receipts and Lock returns never record setup events.
  func recordCompletedSetup(mode: IOSRecoverySession.Mode) {
    guard let bridge, let current = bridge.captureSecurityLogTicket(), !current.hidden else { return }
    IOSWalletSecurityLog.shared.record(current, kind: mode == .create ? .created : .restored) { [weak self] in
      self?.bridge?.securityLogWorkerCurrent(current) == true
    }
  }

  /// Main-thread only. Cleared failures waiting for the standard vault's log to be reachable.
  private var pendingClearedFailures = 0

  /// Records wrong PIN or password entries a successful check cleared, in the standard vault only.
  func recordClearedFailures(_ count: Int) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.pendingClearedFailures = min(255, self.pendingClearedFailures + count)
      self.flushClearedFailures(retries: 20)
    }
  }

  // An unlock can still be settling when its reply arrives, and the budget is already reset,
  // so the count waits in memory and is retried briefly; a later report adds to it.
  private func flushClearedFailures(retries: Int) {
    guard pendingClearedFailures > 0, let bridge else { return }
    guard let current = bridge.captureSecurityLogTicket(), !current.hidden else {
      if retries > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
          self?.flushClearedFailures(retries: retries - 1)
        }
      }
      return
    }
    let count = pendingClearedFailures
    pendingClearedFailures = 0
    IOSWalletSecurityLog.shared.record(current, kind: .failedUnlock, count: count) { [weak self] in
      self?.bridge?.securityLogWorkerCurrent(current) == true
    }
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
        IOSWalletSecurityLog.shared.record(current, kind: kind) { [weak self] in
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
      IOSWalletSecurityLog.shared.record(ticket, kind: kind) { [weak self] in
        self?.bridge?.securityLogWorkerCurrent(ticket) == true
      }
      result(nil)
    } else {
      IOSWalletSecurityLog.shared.read(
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
