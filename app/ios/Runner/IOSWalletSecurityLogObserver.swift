import Flutter
import Foundation

/// What the thin relay needs from the native bridge.
protocol IOSWalletSecurityLogHost: AnyObject {
  func securityLogFacts() -> UInt32
  func securityLogCanDeliver() -> Bool
  func postSecurityLogDelivery(_ delivery: @escaping () -> Void)
}

/// Thin relay from native completion hooks and Flutter's two security-log channel
/// methods to Rust's security log owner. Never delays or alters the observed result.
final class IOSWalletSecurityLogObserver {
  typealias EventNative = (_ event: UInt32, _ facts: UInt32, _ arg: UInt64, _ localDay: UInt32) -> VaultLifecycleResult
  typealias SignalNative = (_ source: UInt32, _ session: Data, _ localDay: UInt32, _ facts: UInt32) -> VaultLifecycleResult
  private weak var bridge: IOSWalletSecurityLogHost?
  private let log: IOSWalletSecurityLog
  private let eventNative: EventNative
  private let signalNative: SignalNative

  init(bridge: IOSWalletSecurityLogHost, log: IOSWalletSecurityLog = .shared,
       event: @escaping EventNative = IOSWalletSecurityLogObserver.nativeEvent,
       signal: @escaping SignalNative = IOSWalletSecurityLogObserver.nativeSignal) {
    self.bridge = bridge; self.log = log
    self.eventNative = event; self.signalNative = signal
  }

  private static func nativeEvent(_ event: UInt32, _ facts: UInt32, _ arg: UInt64,
                                  _ localDay: UInt32) -> VaultLifecycleResult {
    vault_security_event(event, facts, arg, localDay)
  }

  private static func nativeSignal(_ source: UInt32, _ session: Data, _ localDay: UInt32,
                                   _ facts: UInt32) -> VaultLifecycleResult {
    session.withUnsafeBytes { raw in
      vault_security_signal(
        source, raw.bindMemory(to: UInt8.self).baseAddress, session.count, localDay, facts)
    }
  }

  private func relay(_ call: () -> VaultLifecycleResult) -> VaultLifecycleResult {
    let result = call()
    if result.status == 0, result.flags & VAULT_SECURITY_FLAG_LOG_FLUSH != 0 {
      log.scheduleFlush()
    }
    return result
  }

  private func event(_ event: UInt32, facts: UInt32, arg: UInt64, localDay: UInt32) -> VaultLifecycleResult {
    relay { eventNative(event, facts, arg, localDay) }
  }

  private func signal(source: UInt32, session: Data, localDay: UInt32, facts: UInt32) -> VaultLifecycleResult {
    relay { signalNative(source, session, localDay, facts) }
  }

  func beginPhraseView() -> UInt64 {
    guard let bridge else { return 0 }
    return event(VAULT_SECURITY_EVENT_BEGIN, facts: bridge.securityLogFacts(),
                 arg: UInt64(VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED), localDay: 0).ticket
  }

  func endPhraseView(_ ticket: UInt64) {
    guard ticket != 0, let bridge else { return }
    _ = event(VAULT_SECURITY_EVENT_END, facts: bridge.securityLogFacts(), arg: ticket,
              localDay: log.currentDay())
  }

  func cancelPhraseView(_ ticket: UInt64) {
    guard ticket != 0 else { return }
    _ = event(VAULT_SECURITY_EVENT_CANCEL, facts: 0, arg: ticket, localDay: 0)
  }

  /// The admitted native setup invokes this once after durable completion.
  func recordCompletedSetup(mode: IOSRecoveryMode) {
    guard let bridge else { return }
    let source = mode == .create ? VAULT_SECURITY_SOURCE_SETUP_CREATED : VAULT_SECURITY_SOURCE_SETUP_RESTORED
    _ = event(VAULT_SECURITY_EVENT_RECORD, facts: bridge.securityLogFacts(), arg: UInt64(source),
              localDay: log.currentDay())
  }

  func flushPending() {
    guard let bridge else { return }
    _ = event(VAULT_SECURITY_EVENT_FLUSH_PENDING, facts: bridge.securityLogFacts(), arg: 0,
              localDay: log.currentDay())
  }

  private static func error(code: String, message: String) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  // A prompt is not a completion. Follow the accepted ticket across secret-channel replies.
  func credentialCompletion(_ call: FlutterMethodCall) -> ([String: Any]) -> Void {
    let report = wrap(call) { _ in }
    return { terminal in
      guard terminal["next"] as? String == "done",
            let result = terminal["result"] as? [String: Any],
            result["outcome"] as? String == "completed" else { report(nil); return }
      report(result["value"])
    }
  }

  func wrap(_ call: FlutterMethodCall, original: @escaping FlutterResult) -> FlutterResult {
    guard let source = Self.observedSources[call.method], let bridge else { return original }
    let ticket = event(VAULT_SECURITY_EVENT_BEGIN, facts: bridge.securityLogFacts(),
                       arg: UInt64(source), localDay: 0).ticket
    let deliveredGate = NSLock()
    var delivered = false
    return { [weak self] value in
      deliveredGate.lock(); let first = !delivered; delivered = true; deliveredGate.unlock()
      if first, let self, let bridge = self.bridge, ticket != 0 {
        if Self.matchesCompletion(call.method, value) {
          _ = self.event(VAULT_SECURITY_EVENT_END, facts: bridge.securityLogFacts(), arg: ticket,
                         localDay: log.currentDay())
        } else {
          _ = self.event(VAULT_SECURITY_EVENT_CANCEL, facts: 0, arg: ticket, localDay: 0)
        }
      }
      original(value)
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) -> Bool {
    guard call.method == "securityLogRead" || call.method == "securityLogRecordSignal" else {
      return false
    }
    let isSignal = call.method == "securityLogRecordSignal"
    guard let (session, kind) = IOSSecurityLogSource.request(call.arguments, signal: isSignal),
          let selection = IOSWalletSelectionSession(wire: session) else {
      result(Self.error(code: "invalid_argument", message: "Invalid local event request."))
      return true
    }
    guard let bridge else {
      result(Self.error(code: "vault_unavailable", message: "Local events are unavailable now."))
      return true
    }
    let facts = bridge.securityLogFacts()
    if let kind {
      let source = kind == .network ? VAULT_SECURITY_SOURCE_NETWORK : VAULT_SECURITY_SOURCE_IGNORED
      let answer = signal(source: source, session: selection.bytes,
                          localDay: log.currentDay(), facts: facts)
      if answer.status == 0 {
        result(nil)
      } else {
        result(Self.error(code: "vault_unavailable", message: "Local events are unavailable now."))
      }
    } else {
      log.read(session: selection.bytes, facts: facts) { [weak self] events in
        bridge.postSecurityLogDelivery {
          guard let self, let bridge = self.bridge else { return }
          if !bridge.securityLogCanDeliver() {
            result(Self.error(code: "vault_cancelled", message: "Local events are unavailable now."))
            return
          }
          switch events {
          case .success(let values):
            result(["version": 1, "session": session, "events": values.map(\.channelValue)])
          case .failure(let error):
            let cancelled = (error as? IOSVaultFailure) == .cancelled
            result(Self.error(
              code: cancelled ? "vault_cancelled" : "vault_unavailable",
              message: cancelled ? "Local events are unavailable now." : "Local events could not be read."))
          }
        }
      }
    }
    return true
  }

  static func observes(_ method: String) -> Bool { observedSources[method] != nil }

  private static let observedSources: [String: UInt32] = [
    "finishSharedSpend": VAULT_SECURITY_SOURCE_ROUND_RESPONSE,
    "launchVaultPasscodeChange": VAULT_SECURITY_SOURCE_PASSCODE_CHANGED,
    "configureVaultBiometrics": VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED,
    "configureVaultSigningSettings": VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED,
  ]

  private static func matchesCompletion(_ method: String, _ value: Any?) -> Bool {
    guard let map = value as? [String: Any] else { return false }
    switch method {
    case "finishSharedSpend": return map["phase"] as? String == "response"
    case "launchVaultPasscodeChange": return map["status"] as? String == "changed"
    case "configureVaultBiometrics", "configureVaultSigningSettings":
      return map["status"] as? String == "configured"
    default: return false
    }
  }
}
