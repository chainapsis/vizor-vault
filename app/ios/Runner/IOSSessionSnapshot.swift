import Foundation

/// Decodes Rust's value-free session projection and forwards bounded context
/// metadata. No native method classification, data-owner cache or revision.
struct IOSSessionSnapshot {
  typealias Read = (UInt32) -> VaultSessionSnapshotResult
  typealias Check = (UInt32, UnsafeBufferPointer<UInt8>) -> VaultWalletContextCheckResult
  enum Failure: Error { case storage, changed }
  struct Decision {
    let required: Bool
    let context: IOSWalletContext?
  }
  private let read: Read
  private let check: Check

  init(read: @escaping Read = { vault_session_snapshot($0) },
       check: @escaping Check = { vault_wallet_context_check($0, $1.baseAddress, $1.count) }) {
    self.read = read; self.check = check
  }

  private static func context(kind: UInt32, generation: UInt64) -> IOSWalletContext? {
    let value: IOSPassphraseContextKind
    switch kind {
    case 0: value = .unavailable
    case 1: value = .base
    case 2: value = .passphrase
    default: return nil
    }
    guard (kind == 0) == (generation == 0) else { return nil }
    return IOSWalletContext(kind: value, generation: generation)
  }

  static func decode(_ result: VaultSessionSnapshotResult) -> [String: Any]? {
    guard result.status == 0, result.revision > 0, result.revision <= UInt64(Int64.max),
          (1...4).contains(result.selection), result.hidden <= 3, result.fault <= 1,
          result.flags & ~(3 | VAULT_SNAPSHOT_RUST_OPERATION_ACTIVE | VAULT_SNAPSHOT_PRIVATE_PRESENTATION) == 0,
          result.kind == 0 || (result.selection == 2 && result.fault == 0),
          result.kind != 1 || result.hidden == 0,
          result.kind != 2 || result.hidden == 2,
          let context = context(kind: result.kind, generation: result.generation) else { return nil }
    let selection = ["locked", "open", "switching", "locking"][Int(result.selection - 1)]
    let hidden = ["none", "opening", "open", "closing"][Int(result.hidden)]
    return ["version": 1, "revision": String(result.revision), "selection": selection,
      "hidden": hidden, "context": context.fields,
      "fault": result.fault == 0 ? "none" : "storage",
      "lockFailed": result.flags & VAULT_SNAPSHOT_LOCK_FAILED != 0,
      "addition": result.flags & VAULT_SNAPSHOT_ADDITION != 0]
  }

  func fields(nativeFault: Bool) -> [String: Any]? { Self.decode(read(nativeFault ? 1 : 0)) }

  /// Deliberately copies a fixed metadata allow-list. Never serialize the
  /// incoming payload, credentials, addresses, PCZT, memo or response body.
  static func metadata(method: String, arguments: Any?, reply: Any? = nil) -> Data? {
    // Inspect lazily before JSON allocates copies of attacker-controlled text.
    func bounded(_ value: String) -> Bool {
      var count = 0
      for byte in value.utf8 {
        count += 1
        if count > 128 || byte < 0x20 || byte > 0x7e { return false }
      }
      return true
    }
    guard bounded(method) else { return nil }
    var fields: [String: Any] = ["method": method]
    if let arguments = arguments as? [String: Any] {
      for key in ["contextKind", "contextGeneration", "id"] {
        if let value = arguments[key] as? String {
          guard bounded(value) else { continue }
          fields[key] = value
        }
      }
    }
    if let reply = reply as? [String: Any] {
      var copied: [String: Any] = [:]
      for key in ["id", "ownerId", "phase", "outcome"] {
        if let value = reply[key] as? String {
          guard bounded(value) else { continue }
          copied[key] = value
        }
      }
      if let version = reply["version"] as? NSNumber,
         CFGetTypeID(version) != CFBooleanGetTypeID(),
         ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: version.objCType)) {
        copied["version"] = version
      }
      fields["reply"] = copied
    }
    guard let encoded = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
          encoded.count <= 1024 else { return nil }
    return encoded
  }

  func contextCheck(stage: UInt32, method: String, arguments: Any?, reply: Any? = nil)
    -> Result<Decision, Failure> {
    guard stage == 1 || stage == 2 else { return .failure(.storage) }
    guard let metadata = Self.metadata(method: method, arguments: arguments, reply: reply) else {
      return .failure(.changed)
    }
    let result = metadata.withUnsafeBytes { raw in check(stage, raw.bindMemory(to: UInt8.self)) }
    guard result.reserved == 0, result.required <= 1 else { return .failure(.storage) }
    guard result.status == 0 else {
      guard VaultNativeStatusTable.sessionContextErrors.contains(result.status), result.required == 1,
            result.kind == 0, result.generation == 0 else { return .failure(.storage) }
      return .failure(result.status == VaultStatusCode.internalError ? .storage : .changed)
    }
    if result.required == 0 {
      guard result.kind == 0, result.generation == 0 else { return .failure(.storage) }
      return .success(Decision(required: false, context: nil))
    }
    guard let context = Self.context(kind: result.kind, generation: result.generation),
          context.kind != .unavailable else { return .failure(.storage) }
    return .success(Decision(required: true, context: context))
  }
}
