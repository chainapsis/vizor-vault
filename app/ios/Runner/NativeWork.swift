import Foundation
import UIKit

/// Relays the Rust camera permission snapshot to the OS prompt.
final class IOSCameraPermissionBridge {
  private let sendEvent: (UInt32, UInt64) -> VaultLifecycleResult?
  private var reply: ((UInt32) -> Void)?
  private var prompt: ((@escaping (Bool) -> Void) -> Void)?

  init(sendEvent: @escaping (UInt32, UInt64) -> VaultLifecycleResult?) {
    self.sendEvent = sendEvent
  }

  func request(osStatus: UInt32, prompt: @escaping (@escaping (Bool) -> Void) -> Void,
               reply: @escaping (UInt32) -> Void) {
    precondition(Thread.isMainThread)
    if self.reply != nil {
      // Rust answers a second request while the first is pending.
      let result = sendEvent(VAULT_LIFECYCLE_PERMISSION_REQUEST, UInt64(osStatus))
      let code: UInt32
      if let result, result.status == 0 {
        code = result.reply != 0 ? result.reply : VAULT_LIFECYCLE_REPLY_BUSY
      } else { code = VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE }
      reply(code)
      return
    }
    self.reply = reply; self.prompt = prompt
    guard let result = sendEvent(VAULT_LIFECYCLE_PERMISSION_REQUEST, UInt64(osStatus)) else {
      finish(code: VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE); return
    }
    if result.status != 0 { finish(code: VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE) }
    else if result.reply != 0 { finish(code: result.reply) }
  }

  private func sendPermission(_ event: UInt32, _ ticket: UInt64) {
    if sendEvent(event, ticket)?.status != 0 { finish(code: VAULT_LIFECYCLE_REPLY_PERMISSION_UNAVAILABLE) }
  }

  func effect() {
    precondition(Thread.isMainThread)
    let snapshot = vault_permission_snapshot(0)
    guard snapshot.ticket != 0 else { return }
    switch snapshot.phase {
    case VAULT_PERMISSION_PHASE_PROMPT:
      let ticket = snapshot.ticket
      if let prompt {
        prompt { [weak self] granted in
          let deliver: () -> Void = {
            self?.sendPermission(granted ? VAULT_LIFECYCLE_PERMISSION_GRANTED
                                        : VAULT_LIFECYCLE_PERMISSION_DENIED, ticket)
          }
          if Thread.isMainThread { deliver() } else { DispatchQueue.main.async(execute: deliver) }
        }
      } else { sendPermission(VAULT_LIFECYCLE_PERMISSION_FAILED, ticket) }
    case VAULT_PERMISSION_PHASE_COMPLETE, VAULT_PERMISSION_PHASE_REVOKED:
      if snapshot.outcome != 0 { finish(code: snapshot.outcome) }
    default: break
    }
    let ack = snapshot.ticket | (UInt64(1) << 63) | (UInt64(snapshot.phase & 0x7) << 60)
    sendPermission(VAULT_LIFECYCLE_EFFECTS_DONE, ack)
  }

  private func finish(code: UInt32) {
    guard let completion = reply else { return }
    reply = nil; prompt = nil
    completion(code)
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
