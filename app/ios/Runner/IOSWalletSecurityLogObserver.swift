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
    guard let bridge, let current = bridge.captureSecurityLogTicket() else { return }
    IOSWalletSecurityLog.shared.record(
      walletID: current.walletID, kind: mode == .create ? .created : .restored,
      session: current.session
    ) { [weak self] in self?.bridge?.securityLogWorkerCurrent(current) == true }
  }

  private static func error(code: String, message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  func wrap(_ call: FlutterMethodCall, original: @escaping FlutterResult) -> FlutterResult {
    guard IOSSecurityLogSource.methods.contains(call.method), let bridge else { return original }
    let initial = bridge.captureSecurityLogTicket()
    var metadataChanged = true
    if ["vaultPresentationWrite", "vaultAvatarWrite"].contains(call.method) {
      metadataChanged = false
      if initial != nil, let before = bridge.securityLogSelectedPresentation(),
         let args = call.arguments as? [String: Any] {
        metadataChanged = call.method == "vaultPresentationWrite"
          ? (before.name != (args["name"] as? String)) ||
            (args.keys.contains("avatar") &&
              (before.avatar == 0 ? nil : String(format: "%02d", before.avatar)) != (args["avatar"] as? String))
          : (before.avatar == 0 ? nil : String(format: "%02d", before.avatar)) != args["avatar"] as? String
      }
    }
    let previous = bridge.securityLogExperimentalSetting(call.method)
    let previousDelay = initial != nil && call.method == "autoLockSet"
      ? bridge.securityLogAutoLockDelay() : nil
    // The review this call approves; a successful finish has already released it.
    let publicKeys = bridge.securityLogReviewsPublicKeys
    let deliveredGate = NSLock()
    var delivered = false
    return { [weak self] value in
      deliveredGate.lock(); let first = !delivered; delivered = true; deliveredGate.unlock()
      if first, let self, let bridge = self.bridge,
         let kind = IOSSecurityLogSource.event(
          method: call.method, arguments: call.arguments, response: value,
          previousEnabled: previous, metadataChanged: metadataChanged,
          eligibleAtStart: initial != nil, previousDelaySeconds: previousDelay, publicKeys: publicKeys),
         let current = call.method == "finishSharedSpend" ? initial :
            IOSSecurityLogSource.completionSession(
              method: call.method, initial: initial?.session, response: value)
              .flatMap { bridge.captureSecurityLogTicket(session: $0) },
         initial?.walletID == current.walletID {
        IOSWalletSecurityLog.shared.record(
          walletID: current.walletID, kind: kind, session: current.session
        ) { [weak self] in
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
      IOSWalletSecurityLog.shared.record(
        walletID: ticket.walletID, kind: kind, session: ticket.session
      ) { [weak self] in
        self?.bridge?.securityLogWorkerCurrent(ticket) == true
      }
      result(nil)
    } else {
      IOSWalletSecurityLog.shared.read(
        walletID: ticket.walletID, session: ticket.session,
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
